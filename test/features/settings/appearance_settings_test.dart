import 'package:flutter/material.dart';
import 'package:trace/app/trace_app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/settings/application/appearance_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('switch the app theme and reopen Trace', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = find.byType(MaterialApp);
    ThemeMode? mode() => tester.widget<MaterialApp>(app).themeMode;

    Future<void> select(String label) async {
      await tester.tap(find.byKey(const Key('appearance-theme')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const TraceApp());
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.system);
    await tester.tap(find.byIcon(Icons.settings_outlined).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('appearance-theme')));
    await tester.pumpAndSettle();
    await select('Light');
    expect(mode(), ThemeMode.light);
    await select('Dark');
    expect(mode(), ThemeMode.dark);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const TraceApp());
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.dark);
    final context = tester.element(find.byKey(const Key('page-toolbar')));
    expect(Theme.of(context).brightness, Brightness.dark);
  });

  test(
    'appearance choices persist and Trace defaults can be restored',
    () async {
      SharedPreferences.setMockInitialValues({});
      final first = AppearanceSettings();
      await first.load();
      expect(first.mediaSuggestions, isFalse);
      expect(first.stickerSize, 144);
      expect(first.chatPeekWidth, 28);
      expect(first.useProfileBackground, isTrue);

      first.setMediaSuggestions(true);
      first.setStickerSize(192);
      first.setChatPeekWidth(0);
      first.setSeparateGroups(true);
      first.setUseProfileBackground(false);
      first.setBackgroundBlur(12);
      await first.flush();

      final second = AppearanceSettings();
      await second.load();
      expect(second.mediaSuggestions, isTrue);
      expect(second.stickerSize, 192);
      expect(second.chatPeekWidth, 0);
      expect(second.separateGroups, isTrue);
      expect(second.useProfileBackground, isFalse);
      expect(second.backgroundBlur, 12);

      second.setMediaSuggestions(false);
      await second.flush();
      final disabled = AppearanceSettings();
      await disabled.load();
      expect(disabled.mediaSuggestions, isFalse);
      disabled.dispose();

      second.setMediaSuggestions(true);
      await second.reset();
      final restored = AppearanceSettings();
      await restored.load();
      expect(restored.mediaSuggestions, isFalse);
      expect(restored.stickerSize, 144);
      expect(restored.chatPeekWidth, 28);
      expect(restored.separateGroups, isFalse);
      expect(restored.useProfileBackground, isTrue);
      expect(restored.backgroundBlur, 48);

      first.dispose();
      second.dispose();
      restored.dispose();
    },
  );
}
