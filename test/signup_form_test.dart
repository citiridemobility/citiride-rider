import 'package:citiride/features/auth/presentation/enter_number_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
    expect(find.text('Terms of Service'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
  });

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
