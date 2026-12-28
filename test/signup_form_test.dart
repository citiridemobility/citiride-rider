import 'package:citiride/features/auth/presentation/enter_number_screen.dart';
import 'package:citiride/app/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final loader = FontLoader('Poppins')
      ..addFont(rootBundle.load('assets/fonts/Poppins-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Poppins-SemiBold.ttf'));
    await loader.load();
  });

  testWidgets('signup requires details and agreement', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EnterNumberScreen()));

    FilledButton button() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Continue'),
    );

    await tester.enterText(
      find.byKey(const ValueKey('signup-first-name')),
      'Ada',
    );
    await tester.enterText(
      find.byKey(const ValueKey('signup-last-name')),
      'Okafor',
    );
    await tester.enterText(
      find.byKey(const ValueKey('signup-phone-number')),
      '08012345678',
    );
    await tester.enterText(
      find.byKey(const ValueKey('auth-email-field')),
      'ada@example.com',
    );
    tester.testTextInput.hide();
    await tester.pump();
    expect(button().onPressed, null);

    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(button().onPressed != null, true);
    final consent = tester.widget<Text>(
      find.byKey(const ValueKey('signup-consent-text')),
    );
    expect(
      consent.textSpan!.toPlainText(),
      'I have read the Terms of Service and Privacy Policy',
    );
  });

  testWidgets('consent links stay inline and open their correct pages', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final openedUrls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') {
        openedUrls.add((call.arguments as Map)['url'] as String);
        return true;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.dark, home: const EnterNumberScreen()),
    );
    final consentFinder = find.byKey(const ValueKey('signup-consent-text'));
    final consent = tester.widget<Text>(consentFinder).textSpan!.toPlainText();
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: consentFinder, matching: find.byType(RichText)),
    );
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: consent.length),
    );
    expect(
      boxes.map((box) => box.top).toSet(),
      hasLength(1),
      reason:
          'available=${paragraph.size.width}, text=${paragraph.getMaxIntrinsicWidth(double.infinity)}',
    );

    Future<void> tapPhrase(String phrase) async {
      final start = consent.indexOf(phrase);
      final box = paragraph
          .getBoxesForSelection(
            TextSelection(
              baseOffset: start,
              extentOffset: start + phrase.length,
            ),
          )
          .single;
      await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
      await tester.pump();
    }

    await tapPhrase('Terms of Service');
    await tapPhrase('Privacy Policy');
    expect(openedUrls, [
      'https://www.citiride.com.ng/terms-of-use',
      'https://www.citiride.com.ng/privacy-policy',
    ]);
  });

  testWidgets(
    'consent text remains visible on narrow screens with larger text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.25)),
            child: child!,
          ),
          home: const EnterNumberScreen(),
        ),
      );
      expect(find.byKey(const ValueKey('signup-consent-text')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('login continues to require only an email', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: EnterNumberScreen(intent: 'login')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('auth-email-field')),
      'ada@example.com',
    );
    await tester.pump();
    expect(
      tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Continue'),
              )
              .onPressed !=
          null,
      true,
    );
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('review login requires a password', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: EnterNumberScreen(intent: 'login')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('auth-email-field')),
      'review@example.com',
    );
    tester.testTextInput.hide();
    await tester.pump();
    await tester.tap(find.text('Review account sign in'));
    await tester.pump();
    FilledButton button() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Continue'),
    );
    expect(button().onPressed, null);
    await tester.enterText(
      find.widgetWithText(TextField, 'Review password'),
      'test-password',
    );
    await tester.pump();
    expect(button().onPressed != null, true);
  });
}
