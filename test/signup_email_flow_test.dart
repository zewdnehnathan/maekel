import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maekel/app/maekel_app.dart';
import 'package:maekel/app/router.dart';
import 'package:maekel/features/auth/providers/auth_provider.dart';
import 'package:maekel/features/auth/screens/signup_email_screen.dart';

void main() {
  for (final isNew in [true, false]) {
    testWidgets(
      isNew ? 'new users may skip the email step' : 'returning users go home',
      (tester) async {
        final auth = _TestAuth(signupEmailPending: isNew);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [authProvider.overrideWith(() => auth)],
            child: const MaekelApp(),
          ),
        );
        await tester.pump();
        final context = tester.element(find.byType(MaekelApp));
        final repo = ProviderScope.containerOf(context, listen: false);
        final router = repo.read(routerProvider);
        router.go(AppRoutes.otp);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.textContaining('555555'), findsNothing);
        expect(find.textContaining('Mock OTP'), findsNothing);
        await tester.enterText(find.byType(EditableText), '555555');
        await tester.tap(find.text('Verify'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        if (isNew) {
          expect(find.byType(SignupEmailScreen), findsOneWidget);
          expect(find.text('Email address (optional)'), findsOneWidget);
          await tester.tap(find.text('Skip'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(auth.skippedEmail, isTrue);
        } else {
          expect(find.byType(SignupEmailScreen), findsNothing);
        }
        expect(router.routeInformationProvider.value.uri.path, AppRoutes.home);
        // Home staggers module card animations after mounting.
        await tester.pump(const Duration(seconds: 1));
      },
    );
  }
}

class _TestAuth extends AuthNotifier {
  _TestAuth({required this.signupEmailPending});

  final bool signupEmailPending;
  bool skippedEmail = false;

  @override
  AuthState build() => const AuthState(pendingPhoneE164: '+251900000100');

  @override
  Future<bool> verifyOtp(String code, {String? qaKey}) async {
    state = AuthState(
      signupEmailPending: signupEmailPending,
      session: const AuthSession(
        userId: 'test-user',
        phoneE164: '+251900000100',
        accessToken: 'test-token',
      ),
    );
    return true;
  }

  @override
  Future<void> completeSignupEmail({String? email}) async {
    skippedEmail = email == null;
    state = state.copyWith(signupEmailPending: false);
  }
}
