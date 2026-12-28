import 'dart:convert';

import 'package:citiride/core/auth/citiride_auth_service.dart';
import 'package:citiride/core/auth/citiride_otp_client.dart';
import 'package:citiride/features/wallet/presentation/wallet_email_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets(
    'wallet review verification opens only after an email is entered',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: WalletEmailScreen()));
      final reviewButton = find.widgetWithText(
        TextButton,
        'Use review password',
      );
      expect(tester.widget<TextButton>(reviewButton).onPressed, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('wallet-email-field')),
        'review@example.com',
      );
      tester.testTextInput.hide();
      await tester.pump();
      await tester.tap(reviewButton);
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(AlertDialog, 'Review account verification'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'review login uses the rider role and requires a UID and token',
    () async {
      final client = CitirideOtpClient(
        baseUrl: 'https://example.test',
        client: MockClient((request) async {
          expect(request.url.path, '/v1/play-review/login');
          expect(jsonDecode(request.body)['role'], 'rider');
          return http.Response(
            jsonEncode({'uid': 'review-uid', 'firebaseCustomToken': 'token'}),
            200,
          );
        }),
      );
      final result = await client.reviewLogin(
        email: 'review@example.com',
        password: 'password',
      );
      expect(result.uid, 'review-uid');
      expect(result.token, 'token');
    },
  );

  test('review login rejects a response missing its identity', () async {
    final client = CitirideOtpClient(
      baseUrl: 'https://example.test',
      client: MockClient(
        (_) async =>
            http.Response(jsonEncode({'firebaseCustomToken': 'token'}), 200),
      ),
    );
    await expectLater(
      client.reviewLogin(email: 'review@example.com', password: 'password'),
      throwsA(isA<CitirideAuthException>()),
    );
  });
}
