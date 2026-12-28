import 'package:citiride/features/settings/presentation/settings_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('settings opens the account deletion support page', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    String? openedUrl;
    var canOpen = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'launch') {
        openedUrl = (call.arguments as Map)['url'] as String?;
        return canOpen;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.tap(find.text('Delete account and data'));
    await tester.pump();
    expect(openedUrl, 'https://www.citiride.com.ng/support');

    canOpen = false;
    await tester.tap(find.text('Delete account and data'));
    await tester.pump();
    expect(
      find.text(
        'Visit www.citiride.com.ng/support to request account deletion.',
      ),
      findsOneWidget,
    );
  });
}
