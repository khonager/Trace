import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:trace/features/chat/application/configured_media_search_client.dart';
import 'package:trace/features/chat/application/media_search.dart';

/// Private QA entry only. Never imported from the normal Trace app.
String? qaKey(
  TargetPlatform platform, {
  required bool debug,
  required bool web,
  required String android,
  required String ios,
}) {
  if (!debug || web || android.isNotEmpty && ios.isNotEmpty) return null;
  final key = switch (platform) {
    TargetPlatform.android => android,
    TargetPlatform.iOS => ios,
    _ => '',
  };
  return RegExp(r'^[A-Za-z0-9_-]{6,160}$').hasMatch(key) ? key : null;
}

void main() {
  final key = qaKey(
    defaultTargetPlatform,
    debug: kDebugMode,
    web: kIsWeb,
    android: const String.fromEnvironment('TRACE_KLIPY_ANDROID_TEST_KEY'),
    ios: const String.fromEnvironment('TRACE_KLIPY_IOS_TEST_KEY'),
  );
  runApp(
    MaterialApp(
      home: key == null
          ? const Scaffold(
              body: Center(
                child: Text('Private mobile QA configuration required.'),
              ),
            )
          : KlipyPreview(search: KlipySearch(key)),
    ),
  );
}

class KlipyPreview extends StatefulWidget {
  const KlipyPreview({super.key, required this.search});
  final MediaSearchPort search;
  @override
  State<KlipyPreview> createState() => _PreviewState();
}

class _PreviewState extends State<KlipyPreview> {
  bool started = false;
  final sections = <MediaSearchKind, List<MediaSearchResult>?>{};
  Future<void> _search(MediaSearchKind kind) async {
    try {
      final results = await widget.search.search(
        query: 'wave',
        kind: kind,
        safety: MediaSearchSafety.strict,
      );
      if (mounted) setState(() => sections[kind] = results);
    } catch (_) {
      if (mounted) setState(() => sections[kind] = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('KLIPY · Private QA')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Search KLIPY for “wave” once per category. Preview only.'),
        FilledButton(
          onPressed: started
              ? null
              : () async {
                  setState(() => started = true);
                  await Future.wait(MediaSearchKind.values.map(_search));
                },
          child: const Text('Search KLIPY'),
        ),
        for (final kind in MediaSearchKind.values) ...[
          Text(
            kind == MediaSearchKind.gif ? 'GIFs' : 'Stickers',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (started && !sections.containsKey(kind))
            const Text('Loading…')
          else if (started && sections[kind] == null)
            const Text('Search unavailable')
          else if (started && sections[kind]!.isEmpty)
            const Text('No results')
          else if (started)
            for (final item in sections[kind]!.take(4))
              Image.network(
                item.previewUri.toString(),
                height: 130,
                semanticLabel: item.title,
                errorBuilder: (_, _, _) => const Text('Preview unavailable'),
              ),
        ],
      ],
    ),
  );
}
