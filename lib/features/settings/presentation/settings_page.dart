import 'package:trace/features/notifications/matrix_alerts.dart';
import 'package:trace/core/widgets/profile_picture_viewer.dart';
import 'package:trace/features/lock/hidden_chats.dart';
import 'package:trace/features/lock/lock_widgets.dart';
import 'missing_keys_tile.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trace/app/matrix_session_controller.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/chat/application/attachment_picker.dart';
import 'package:trace/features/settings/application/appearance_settings.dart';
import 'package:trace/features/settings/application/profile_crop.dart';
import 'package:trace/features/settings/application/profile_image_store.dart';
import 'package:trace/features/settings/presentation/profile_picture_editor.dart';

Future<ChatAttachment?> _pickProfilePicture() => pickChatAttachment(
  type: FileType.image,
  dialogTitle: 'Choose a profile picture',
  preferLinuxChooser: true,
);

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    this.controller,
    this.appearance,
    this.profileImageStore = const ProfileImageStore(),
    this.pickProfilePicture,
  });

  final MatrixSessionController? controller;
  final AppearanceSettings? appearance;
  final ProfileImageStore profileImageStore;
  final Future<ChatAttachment?> Function()? pickProfilePicture;

  @override
  Widget build(BuildContext context) => controller == null
      ? _buildContent(context)
      : ListenableBuilder(
          listenable: controller!,
          builder: (context, _) => _buildContent(context),
        );

  Widget _buildContent(BuildContext context) {
    final account = controller?.snapshot.account;
    final appearance = this.appearance ?? AppearanceScope.maybeOf(context);
    return ListView(
      key: const Key('settings-page'),
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 16),
        const Icon(Icons.settings_outlined, size: 28),
        const SizedBox(height: 20),
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium),
        LockSettingsTile(
          onPrivateAccess: () {
            final locks = LockScope.of(context);
            if (locks != null) {
              showPrivateAccess(context, locks, controller?.client);
            }
          },
        ),
        const SizedBox(height: 24),
        if (appearance != null) ...[
          _AppearanceCard(settings: appearance),
          const SizedBox(height: 12),
        ],
        if (account != null &&
            MatrixAlerts.supported &&
            controller?.client is AlertClient)
          AlertSettings(alerts: (controller!.client as AlertClient).alerts),
        if (account == null)
          const Text(
            'Account, privacy, notifications, and experiments will live here.',
          )
        else ...[
          Card(
            child: ListTile(
              key: const Key('matrix-account-profile'),
              leading: InkWell(
                key: const Key('open-own-profile-picture'),
                borderRadius: BorderRadius.circular(40),
                onTap: account.avatarMediaUri == null
                    ? null
                    : () => _showOwnPicture(context, account),
                child: _MatrixAccountAvatar(
                  client: controller!.client,
                  mediaUri: account.avatarMediaUri,
                  initials: _initials(account.displayName),
                ),
              ),
              title: Text(account.displayName),
              subtitle: Text(
                '${account.userId} · Tap to copy\n${account.homeserver.host}',
              ),
              trailing: IconButton(
                key: const Key('edit-matrix-profile'),
                tooltip: 'Edit profile',
                onPressed: () => _editProfile(context, account),
                icon: const Icon(Icons.edit_outlined),
              ),
              onTap: () => _copyUserId(context, account.userId),
              isThreeLine: true,
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ExpansionTile(
              key: const Key('profile-switcher'),
              leading: const Icon(Icons.switch_account_outlined),
              title: const Text('Profiles'),
              subtitle: Text(
                '${controller!.savedProfiles.length} ${controller!.savedProfiles.length == 1 ? 'profile' : 'profiles'} on this device',
              ),
              children: [
                for (final profile in controller!.savedProfiles)
                  ListTile(
                    key: Key('profile-${profile.id}'),
                    leading: _MatrixAccountAvatar(
                      client: controller!.client,
                      mediaUri: profile.id == controller!.activeProfileId
                          ? account.avatarMediaUri
                          : null,
                      initials: _initials(profile.displayName),
                    ),
                    title: Text(profile.displayName),
                    subtitle: Text(profile.userId),
                    trailing: profile.id == controller!.activeProfileId
                        ? const Icon(Icons.check_circle)
                        : const Icon(Icons.swap_horiz),
                    onTap:
                        profile.id == controller!.activeProfileId ||
                            controller!.busy
                        ? null
                        : () => _switchProfile(context, profile.id),
                  ),
                const Divider(),
                ListTile(
                  key: const Key('add-profile'),
                  leading: const Icon(Icons.person_add_alt_1_outlined),
                  title: const Text('Add profile'),
                  subtitle: const Text(
                    'Keep another Matrix session ready for quick testing.',
                  ),
                  onTap: controller!.busy ? null : () => _addProfile(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _EncryptionRecoveryCard(
            client: controller!.client,
            onInitialize: () => _initializeRecovery(context),
            onRestore: () => _restoreRecovery(context),
            onReplace: () => _replaceRecovery(context),
          ),
          const SizedBox(height: 12),
          Card(
            child: ExpansionTile(
              leading: const Icon(Icons.devices_outlined),
              title: const Text('Devices and sessions'),
              subtitle: const Text('Review Matrix sessions on your account.'),
              children: [
                FutureBuilder(
                  future: controller!.client.getDevices(),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(),
                      );
                    }
                    if (snapshot.hasError) {
                      return Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Could not load devices: ${snapshot.error}',
                        ),
                      );
                    }
                    final devices = snapshot.data ?? const [];
                    return Column(
                      children: [
                        for (final device in devices)
                          ListTile(
                            leading: Icon(
                              device.crossSigned
                                  ? Icons.verified_user_outlined
                                  : Icons.gpp_maybe_outlined,
                            ),
                            title: Text(
                              '${device.name}${device.isCurrent ? ' · This device' : ''}',
                            ),
                            subtitle: Text(
                              device.crossSigned
                                  ? 'Cross-signed · ${device.id}'
                                  : device.verified
                                  ? 'Trusted locally only · ${device.id}'
                                  : device.isCurrent
                                  ? 'Not verified · Ask a trusted Matrix session to verify this device'
                                  : 'Not verified · ${device.id}',
                            ),
                            trailing: device.isCurrent
                                ? null
                                : PopupMenuButton<String>(
                                    key: Key('device-actions-${device.id}'),
                                    tooltip: 'Session actions',
                                    onSelected: (action) {
                                      if (action == 'verify') {
                                        _startVerification(context, device.id);
                                      } else if (action == 'remove') {
                                        _removeDevice(context, device);
                                      }
                                    },
                                    itemBuilder: (context) => [
                                      if (!device.crossSigned)
                                        const PopupMenuItem(
                                          value: 'verify',
                                          child: ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            leading: Icon(
                                              Icons.verified_user_outlined,
                                            ),
                                            title: Text('Verify device'),
                                          ),
                                        ),
                                      const PopupMenuItem(
                                        value: 'remove',
                                        child: ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: Icon(
                                            Icons.phonelink_erase_outlined,
                                          ),
                                          title: Text('Remove session'),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('matrix-logout-button'),
            onPressed: controller!.busy ? null : () => _confirmLogout(context),
            icon: const Icon(Icons.logout),
            label: const Text('Sign out and remove local data'),
          ),
        ],
      ],
    );
  }

  Future<void> _initializeRecovery(BuildContext context) async {
    final passphrase = await _askSecret(
      context,
      title: 'Set recovery passphrase',
      action: 'Create recovery',
      labelText: 'Recovery passphrase',
    );
    if (passphrase == null || !context.mounted) return;
    try {
      final recoveryKey = await controller!.client.initializeRecovery(
        passphrase,
      );
      if (!context.mounted) return;
      await _showRecoveryKey(context, recoveryKey);
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<void> _replaceRecovery(BuildContext context) async {
    final client = controller!.client;
    if (client is! MatrixRecoveryPort) return;
    final recovery = client as MatrixRecoveryPort;
    try {
      final localKeyCount = await recovery.getLocalRoomKeyCount();
      if (!context.mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Replace encryption recovery?'),
          content: Text(
            'This device has $localKeyCount local message ${localKeyCount == 1 ? 'key' : 'keys'} that can be copied to a new backup. '
            'Messages whose keys exist only in the old backup cannot be recovered without the old key or passphrase. '
            'Replacing recovery also changes your Matrix encryption identity, so other devices and contacts may need to verify you again. '
            'Use another device that can read more of your history first, if you have one.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('confirm-replace-recovery'),
              onPressed: localKeyCount == 0
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      final passphrase = await _askSecret(
        context,
        title: 'Set a new recovery passphrase',
        action: 'Replace recovery',
        labelText: 'New recovery passphrase',
      );
      if (passphrase == null || !context.mounted) return;
      final recoveryKey = await recovery.replaceRecovery(passphrase);
      if (context.mounted) await _showRecoveryKey(context, recoveryKey);
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<void> _showRecoveryKey(
    BuildContext context,
    String recoveryKey,
  ) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Save this recovery key'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Store this key outside this device. You can use it or your passphrase to restore backed-up messages after reinstalling, even if your other devices are lost.',
          ),
          const SizedBox(height: 16),
          SelectableText(recoveryKey),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('I saved it'),
        ),
      ],
    ),
  );

  Future<void> _copyUserId(BuildContext context, String userId) async {
    await Clipboard.setData(ClipboardData(text: userId));
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Matrix ID copied.')));
  }

  Future<void> _editProfile(BuildContext context, MatrixAccount account) async {
    final matrixClient = controller!.client;
    if (matrixClient is! MatrixAccountManagementPort) {
      _showError(context, 'Profile editing is unavailable.');
      return;
    }
    final management = matrixClient as MatrixAccountManagementPort;
    final result = await showDialog<_ProfileEditResult>(
      context: context,
      builder: (context) => _ProfileEditDialog(
        account: account,
        client: controller!.client,
        imageStore: profileImageStore,
        pickProfilePicture: pickProfilePicture ?? _pickProfilePicture,
      ),
    );
    if (result == null || !context.mounted) return;
    final Uri? uploadedAvatarUri;
    try {
      uploadedAvatarUri = await management.updateProfile(
        displayName: result.displayName,
        avatarBytes: result.avatarBytes,
        avatarName: result.avatarBytes == null ? null : 'profile.png',
        avatarMimeType: result.avatarBytes == null ? null : 'image/png',
        removeAvatar: result.removeAvatar,
      );
    } catch (error) {
      if (context.mounted) _showError(context, error);
      return;
    }
    var sourceSaved = true;
    try {
      final key = '${account.homeserver}|${account.userId}';
      if (result.removeAvatar) {
        await profileImageStore.delete(key);
      } else if (result.source != null) {
        await profileImageStore.write(key, uploadedAvatarUri, result.source!);
      }
    } catch (_) {
      sourceSaved = false;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sourceSaved
              ? 'Profile updated.'
              : 'Profile updated, but the source picture could not be saved on this device.',
        ),
      ),
    );
  }

  Future<void> _showOwnPicture(
    BuildContext context,
    MatrixAccount account,
  ) async {
    final uri = account.avatarMediaUri;
    if (uri == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _OwnPictureDialog(
        name: account.displayName,
        image: controller!.client.downloadMedia(uri),
        thumbnail: controller!.client.downloadMediaThumbnail(uri),
      ),
    );
  }

  Future<void> _switchProfile(BuildContext context, String profileId) async {
    try {
      await controller!.switchProfile(profileId);
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<void> _addProfile(BuildContext context) async {
    try {
      await controller!.addProfile();
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<void> _startVerification(BuildContext context, String deviceId) async {
    try {
      await controller!.startDeviceVerification(deviceId);
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<void> _removeDevice(BuildContext context, MatrixDevice device) async {
    final matrixClient = controller!.client;
    if (matrixClient is! MatrixAccountManagementPort) {
      _showError(context, 'Session removal is unavailable.');
      return;
    }
    final management = matrixClient as MatrixAccountManagementPort;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove this session?'),
        content: Text(
          '${device.name}\n\nThis signs the device out and invalidates its Matrix access token.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove session'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await management.removeDevice(device.id);
    } on MatrixReauthenticationRequiredException {
      if (!context.mounted) return;
      final password = await _askSecret(
        context,
        title: 'Confirm your password',
        action: 'Remove session',
        labelText: 'Matrix account password',
      );
      if (password == null || !context.mounted) return;
      try {
        await management.removeDevice(device.id, password: password);
      } catch (error) {
        if (context.mounted) _showError(context, error);
        return;
      }
    } catch (error) {
      if (context.mounted) _showError(context, error);
      return;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('${device.name} was removed.')));
  }

  Future<void> _restoreRecovery(BuildContext context) async {
    final secret = await _askSecret(
      context,
      title: 'Restore encryption keys',
      action: 'Restore',
    );
    if (secret == null || !context.mounted) return;
    try {
      await controller!.client.restoreRecovery(secret);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Encryption recovery restored.')),
        );
      }
    } catch (error) {
      if (context.mounted) _showError(context, error);
    }
  }

  Future<String?> _askSecret(
    BuildContext context, {
    required String title,
    required String action,
    String labelText = 'Recovery key or passphrase',
  }) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) =>
          _SecretDialog(title: title, action: action, labelText: labelText),
    );
    return result?.trim().isEmpty == true ? null : result?.trim();
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Trace will remove the local Matrix session and cached messages from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller!.logout();
  }

  void _showError(BuildContext context, Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
    );
  }

  String _initials(String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return '?';
    final parts = normalized.split(RegExp(r'\s+'));
    return parts.take(2).map((part) => part[0].toUpperCase()).join();
  }
}

class _ProfileEditDialog extends StatefulWidget {
  const _ProfileEditDialog({
    required this.account,
    required this.client,
    required this.imageStore,
    required this.pickProfilePicture,
  });

  final MatrixAccount account;
  final MatrixClientPort client;
  final ProfileImageStore imageStore;
  final Future<ChatAttachment?> Function() pickProfilePicture;

  @override
  State<_ProfileEditDialog> createState() => _ProfileEditDialogState();
}

class _MatrixAccountAvatar extends StatefulWidget {
  const _MatrixAccountAvatar({
    required this.client,
    required this.mediaUri,
    required this.initials,
  });

  final MatrixClientPort client;
  final Uri? mediaUri;
  final String initials;

  @override
  State<_MatrixAccountAvatar> createState() => _MatrixAccountAvatarState();
}

class _MatrixAccountAvatarState extends State<_MatrixAccountAvatar> {
  Future<Uint8List>? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_MatrixAccountAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaUri != widget.mediaUri ||
        oldWidget.client != widget.client) {
      _load();
    }
  }

  void _load() {
    _image = widget.mediaUri == null
        ? null
        : widget.client.downloadMediaThumbnail(widget.mediaUri!);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _image,
    builder: (context, snapshot) => CircleAvatar(
      backgroundImage: snapshot.hasData ? MemoryImage(snapshot.data!) : null,
      child: snapshot.hasData ? null : Text(widget.initials),
    ),
  );
}

class _OwnPictureDialog extends StatefulWidget {
  const _OwnPictureDialog({
    required this.name,
    required this.image,
    required this.thumbnail,
  });

  final String name;
  final Future<Uint8List> image;
  final Future<Uint8List> thumbnail;

  @override
  State<_OwnPictureDialog> createState() => _OwnPictureDialogState();
}

class _OwnPictureDialogState extends State<_OwnPictureDialog> {
  bool _saving = false;

  Future<void> _download() async {
    setState(() => _saving = true);
    try {
      final bytes = await widget.image;
      final format = _pictureFileFormat(bytes);
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save profile picture',
        fileName: 'profile-picture.${format.extension}',
        bytes: bytes,
        mimeType: format.mimeType,
      );
      if (!mounted || saved == null) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Profile picture saved.')));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save profile picture.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ProfilePictureViewer(
    name: widget.name,
    image: widget.image,
    thumbnail: widget.thumbnail,
    downloadAction: IconButton(
      key: const Key('download-own-profile-picture'),
      tooltip: 'Download profile picture',
      onPressed: _saving ? null : _download,
      icon: const Icon(Icons.download_outlined),
    ),
  );
}

({String extension, String mimeType}) _pictureFileFormat(Uint8List bytes) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return (extension: 'png', mimeType: 'image/png');
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return (extension: 'jpg', mimeType: 'image/jpeg');
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    return (extension: 'gif', mimeType: 'image/gif');
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return (extension: 'webp', mimeType: 'image/webp');
  }
  return (extension: 'img', mimeType: 'application/octet-stream');
}

class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard({required this.settings});

  final AppearanceSettings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => Card(
      child: ExpansionTile(
        key: const Key('appearance-settings'),
        leading: const Icon(Icons.palette_outlined),
        title: const Text('Appearance'),
        subtitle: const Text('Shape the chat view on this device'),
        children: [
          ListTile(
            title: const Text('Theme'),
            trailing: DropdownButton<ThemeMode>(
              key: const Key('appearance-theme'),
              value: settings.themeMode,
              items: [
                for (final mode in ThemeMode.values)
                  DropdownMenuItem(
                    value: mode,
                    child: Text(switch (mode) {
                      ThemeMode.system => 'System',
                      ThemeMode.light => 'Light',
                      ThemeMode.dark => 'Dark',
                    }),
                  ),
              ],
              onChanged: (mode) {
                if (mode != null) settings.setThemeMode(mode);
              },
            ),
          ),
          SwitchListTile(
            key: const Key('media-suggestions-switch'),
            title: const Text('Suggest GIFs and stickers'),
            subtitle: const Text(
              'Show matching results only when online suggestions are enabled. Tap to preview before sending.',
            ),
            value: settings.mediaSuggestions,
            onChanged: settings.setMediaSuggestions,
          ),
          if (settings.mediaSuggestions && !settings.gifSource.configured)
            const ListTile(
              key: Key('offline-only-suggestions'),
              leading: Icon(Icons.cloud_off_outlined),
              title: Text('Online suggestions unavailable'),
              subtitle: Text(
                'This build has no dedicated GIPHY search key for suggestions. Use + in chat to search for GIFs and stickers manually.',
              ),
            ),
          if (settings.mediaSuggestions && settings.gifSource.configured)
            SwitchListTile(
              key: const Key('online-gifs-switch'),
              value: settings.onlineGifs,
              title: const Text('Online GIF suggestions'),
              subtitle: const Text(
                'Share up to 50 characters of your draft with GIPHY after a pause.',
              ),
              onChanged: (enable) async {
                if (!enable) {
                  settings.setOnlineGifs(false);
                  return;
                }
                final agree = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    scrollable: true,
                    title: const Text('Share phrases with GIPHY?'),
                    content: const Text(
                      'As you type, Trace sends up to 50 characters from the end of your message to GIPHY after a pause. For short messages, GIPHY receives your entire draft, even in encrypted chats. GIPHY sees your IP address. Filters can miss private details. Trace shares no room ID or chat history.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Keep offline'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Allow online GIFs'),
                      ),
                    ],
                  ),
                );
                if (context.mounted && agree == true) {
                  settings.setOnlineGifs(true);
                }
              },
            ),
          if (settings.onlineGifs)
            SwitchListTile(
              key: const Key('online-stickers-switch'),
              title: const Text('Suggest stickers instead of GIFs'),
              subtitle: const Text('Search one GIPHY collection per phrase.'),
              value: settings.onlineStickers,
              onChanged: settings.setOnlineStickers,
            ),
          _AppearanceSlider(
            key: const Key('sticker-size-slider'),
            label: 'Sticker size',
            value: settings.stickerSize,
            min: 64,
            max: 256,
            valueLabel: '${settings.stickerSize.round()} px',
            onChanged: (value) => settings.setStickerSize(value),
          ),
          _AppearanceSlider(
            key: const Key('chat-edge-preview-slider'),
            label: 'Chat edge preview',
            value: settings.chatPeekWidth,
            min: 0,
            max: 72,
            valueLabel: settings.chatPeekWidth == 0
                ? 'Off'
                : '${settings.chatPeekWidth.round()} px',
            onChanged: (value) => settings.setChatPeekWidth(value),
          ),
          SwitchListTile(
            key: const Key('separate-groups-switch'),
            title: const Text('Separate direct chats and groups'),
            subtitle: const Text('Show groups in their own tab'),
            value: settings.separateGroups,
            onChanged: settings.setSeparateGroups,
          ),
          SwitchListTile(
            key: const Key('profile-background-switch'),
            title: const Text('Use chat pictures as backgrounds'),
            value: settings.useProfileBackground,
            onChanged: settings.setUseProfileBackground,
          ),
          if (settings.useProfileBackground)
            _AppearanceSlider(
              key: const Key('background-blur-slider'),
              label: 'Background blur',
              value: settings.backgroundBlur,
              min: 0,
              max: 80,
              valueLabel: '${settings.backgroundBlur.round()}',
              onChanged: settings.setBackgroundBlur,
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: settings.reset,
              icon: const Icon(Icons.restart_alt),
              label: const Text('Restore Trace defaults'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _AppearanceSlider extends StatelessWidget {
  const _AppearanceSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.valueLabel,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final String valueLabel;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(valueLabel),
          ],
        ),
        Slider(value: value, min: min, max: max, onChanged: onChanged),
      ],
    ),
  );
}

class _ProfileEditDialogState extends State<_ProfileEditDialog> {
  late final TextEditingController _nameController;
  Uint8List? _sourceBytes;
  ui.Image? _previewImage;
  int _decodeGeneration = 0;
  bool _pictureChanged = false;
  bool _sourceIsRetained = false;
  bool _loadingSource = false;
  bool _saving = false;
  ProfileImageTransform _transform = const ProfileImageTransform();
  bool _removeAvatar = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.account.displayName);
    _loadSource();
  }

  Future<void> _loadSource() async {
    final uri = widget.account.avatarMediaUri;
    if (uri == null) return;
    setState(() => _loadingSource = true);
    try {
      final key = '${widget.account.homeserver}|${widget.account.userId}';
      ProfileImageSource? stored;
      try {
        stored = await widget.imageStore.read(key, uri);
      } catch (_) {
        // The Matrix copy is still usable if local support storage fails.
      }
      final ProfileImageSource source;
      if (stored != null) {
        source = stored;
      } else {
        final avatarBytes = await widget.client.downloadMedia(uri);
        try {
          stored = await widget.imageStore.recover(key, uri, avatarBytes);
        } catch (_) {
          // The server copy remains usable if source recovery fails.
        }
        source = stored ?? ProfileImageSource(bytes: avatarBytes);
      }
      if (mounted && !_pictureChanged) {
        _setSource(source, changed: false, retained: stored != null);
      }
    } catch (_) {
      // A name change and choosing a replacement picture remain available.
    } finally {
      if (mounted) setState(() => _loadingSource = false);
    }
  }

  @override
  void dispose() {
    _decodeGeneration++;
    _previewImage?.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _replacePicture() async {
    final ChatAttachment? file;
    try {
      file = await widget.pickProfilePicture();
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not open the file chooser: $error');
      }
      return;
    }
    if (file == null) return;
    Uint8List source;
    try {
      source = await prepareProfileSource(await file.readAsBytes());
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not prepare this picture.');
      return;
    }
    if (!mounted) return;
    final result = await showDialog<ProfilePictureEditResult>(
      context: context,
      builder: (_) => ProfilePictureEditor(
        source: source,
        initialTransform: const ProfileImageTransform(),
      ),
    );
    if (!mounted || result == null) return;
    _setSource(
      ProfileImageSource(bytes: source, transform: result.transform),
      changed: true,
      retained: true,
    );
    await _save(preparedAvatar: result.avatarBytes);
  }

  Future<void> _editPicture() async {
    final source = _sourceBytes;
    if (source == null) return;
    final result = await showDialog<ProfilePictureEditResult>(
      context: context,
      builder: (_) =>
          ProfilePictureEditor(source: source, initialTransform: _transform),
    );
    if (!mounted || result == null) return;
    setState(() {
      _transform = result.transform;
      _pictureChanged = true;
    });
    await _save(preparedAvatar: result.avatarBytes);
  }

  void _removePicture() {
    _clearDecodedImage();
    setState(() {
      _sourceBytes = null;
      _pictureChanged = true;
      _sourceIsRetained = false;
      _removeAvatar = true;
      _error = null;
    });
  }

  Future<void> _save({Uint8List? preparedAvatar}) async {
    setState(() => _saving = true);
    try {
      final source = _sourceBytes;
      final cropped = _pictureChanged && !_removeAvatar && source != null
          ? preparedAvatar ??
                (_previewImage == null
                    ? await renderProfileImage(source, transform: _transform)
                    : await renderProfileImageFromDecoded(
                        _previewImage!,
                        transform: _transform,
                      ))
          : null;
      if (!mounted) return;
      Navigator.pop(
        context,
        _ProfileEditResult(
          displayName: _nameController.text.trim(),
          avatarBytes: cropped,
          source: cropped == null
              ? null
              : ProfileImageSource(bytes: source!, transform: _transform),
          removeAvatar: _removeAvatar,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not render this picture. Try another image.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Matrix profile'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_loadingSource && _sourceBytes == null)
              const SizedBox.square(
                dimension: 84,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_sourceBytes != null)
              RepaintBoundary(
                key: const Key('profile-crop-preview'),
                child: SizedBox.square(
                  dimension: 120,
                  child: ClipOval(
                    child: _previewImage == null
                        ? const Center(child: CircularProgressIndicator())
                        : CustomPaint(
                            painter: ProfileImagePainter(
                              image: _previewImage!,
                              transform: _transform,
                            ),
                          ),
                  ),
                ),
              )
            else
              CircleAvatar(
                radius: 42,
                child: Text(_profileInitials(_nameController.text)),
              ),
            if (_sourceBytes != null && !_sourceIsRetained)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Only the uploaded avatar is available here. Replace it to edit the full image.',
                  textAlign: TextAlign.center,
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (_sourceBytes != null && !_removeAvatar)
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('edit-profile-picture'),
                      onPressed: _previewImage == null ? null : _editPicture,
                      child: const Text('Edit picture'),
                    ),
                  ),
                if (_sourceBytes != null && !_removeAvatar)
                  const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    key: const Key('replace-profile-picture'),
                    onPressed: _replacePicture,
                    child: Text(
                      widget.account.avatarMediaUri == null &&
                              _sourceBytes == null
                          ? 'Add picture'
                          : 'Replace picture',
                    ),
                  ),
                ),
              ],
            ),
            if (widget.account.avatarMediaUri != null || _sourceBytes != null)
              TextButton.icon(
                onPressed: _removePicture,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove picture'),
              ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('matrix-display-name-field'),
              controller: _nameController,
              autofocus: false,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Display name',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 10),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _nameController.text.trim().isEmpty || _saving
              ? null
              : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }

  void _setSource(
    ProfileImageSource source, {
    required bool changed,
    required bool retained,
  }) {
    _clearDecodedImage();
    setState(() {
      _sourceBytes = source.bytes;
      _transform = source.transform;
      _pictureChanged = changed;
      _sourceIsRetained = retained;
      _removeAvatar = false;
      _error = null;
    });
    unawaited(_decodePreview(source));
  }

  void _clearDecodedImage() {
    _decodeGeneration++;
    _previewImage?.dispose();
    _previewImage = null;
  }

  Future<void> _decodePreview(ProfileImageSource source) async {
    final generation = ++_decodeGeneration;
    try {
      final codec = await ui.instantiateImageCodec(source.bytes);
      final ui.Image image;
      try {
        image = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
      if (!mounted || generation != _decodeGeneration) {
        image.dispose();
        return;
      }
      setState(() {
        _previewImage = image;
        if (!_pictureChanged) {
          _transform = source.transformFor(
            Size(image.width.toDouble(), image.height.toDouble()),
          );
        }
      });
    } catch (_) {
      if (mounted && generation == _decodeGeneration) {
        setState(() => _error = 'Could not display this picture.');
      }
    }
  }
}

class _EncryptionRecoveryCard extends StatefulWidget {
  const _EncryptionRecoveryCard({
    required this.client,
    required this.onInitialize,
    required this.onRestore,
    required this.onReplace,
  });

  final MatrixClientPort client;
  final Future<void> Function() onInitialize;
  final Future<void> Function() onRestore;
  final Future<void> Function() onReplace;

  @override
  State<_EncryptionRecoveryCard> createState() =>
      _EncryptionRecoveryCardState();
}

class _EncryptionRecoveryCardState extends State<_EncryptionRecoveryCard> {
  late Future<MatrixRecoveryState> _state = _load();
  bool _busy = false;

  Future<MatrixRecoveryState> _load() {
    final client = widget.client;
    if (client is MatrixRecoveryPort) {
      return (client as MatrixRecoveryPort).getRecoveryState();
    }
    return Future.error(StateError('Recovery status is unavailable.'));
  }

  @override
  void didUpdateWidget(covariant _EncryptionRecoveryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) _state = _load();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _state = _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Card(
    child: FutureBuilder<MatrixRecoveryState>(
      future: _state,
      builder: (context, snapshot) {
        final state = snapshot.data;
        final loading = snapshot.connectionState != ConnectionState.done;
        final unconfigured = state?.unconfigured == true;
        final ready =
            state?.initialized == true &&
            state?.connected == true &&
            state?.deviceCrossSigned == true;
        final restore = state?.initialized == true && !ready;
        final subtitle = loading
            ? 'Checking encryption recovery…'
            : snapshot.hasError
            ? 'Could not check recovery. Tap to retry.'
            : unconfigured
            ? 'Set up a backup before you lose access to this device.'
            : ready
            ? 'Ready on this device. Keep your recovery key or passphrase somewhere safe.'
            : restore
            ? 'Restore with your existing recovery key or passphrase to read '
                  'backed-up messages and approve new sessions in apps such as '
                  'Element. Local trust alone is not enough.'
            : 'Recovery is only partly configured. Existing keys must be preserved.';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              key: const Key('encryption-recovery-status'),
              leading: Icon(
                ready ? Icons.verified_user_outlined : Icons.key_outlined,
              ),
              title: Text(
                unconfigured
                    ? 'Set up encryption recovery'
                    : restore
                    ? 'Restore encryption keys'
                    : 'Encryption recovery',
              ),
              subtitle: Text(subtitle),
              trailing: loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : unconfigured || restore || snapshot.hasError
                  ? const Icon(Icons.chevron_right)
                  : null,
              onTap: _busy || loading
                  ? null
                  : snapshot.hasError
                  ? () => setState(() => _state = _load())
                  : unconfigured
                  ? () => _run(widget.onInitialize)
                  : restore
                  ? () => _run(widget.onRestore)
                  : null,
            ),
            MissingKeysTile(client: widget.client),
            if (state?.initialized == true) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.only(left: 56, right: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('replace-recovery-button'),
                    onPressed: _busy ? null : () => _run(widget.onReplace),
                    child: const Text('Lost your key? Replace recovery'),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    ),
  );
}

class _SecretDialog extends StatefulWidget {
  const _SecretDialog({
    required this.title,
    required this.action,
    required this.labelText,
  });

  final String title;
  final String action;
  final String labelText;

  @override
  State<_SecretDialog> createState() => _SecretDialogState();
}

class _SecretDialogState extends State<_SecretDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      obscureText: true,
      autofocus: true,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: widget.labelText,
        border: const OutlineInputBorder(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('secret-dialog-action'),
        onPressed: _controller.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _controller.text),
        child: Text(widget.action),
      ),
    ],
  );
}

final class _ProfileEditResult {
  const _ProfileEditResult({
    required this.displayName,
    required this.avatarBytes,
    required this.source,
    required this.removeAvatar,
  });

  final String displayName;
  final Uint8List? avatarBytes;
  final ProfileImageSource? source;
  final bool removeAvatar;
}

String _profileInitials(String value) {
  final normalized = value.trim();
  if (normalized.isEmpty) return '?';
  return normalized
      .split(RegExp(r'\s+'))
      .take(2)
      .map((part) => part[0].toUpperCase())
      .join();
}
