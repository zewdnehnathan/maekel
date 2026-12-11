import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/locale/auth_l10n.dart';
import '../../../core/widgets/futuristic_backdrop.dart';
import '../../../core/widgets/glass_panel.dart';
import '../../../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';

class SignupEmailScreen extends ConsumerStatefulWidget {
  const SignupEmailScreen({super.key});

  @override
  ConsumerState<SignupEmailScreen> createState() => _SignupEmailScreenState();
}

class _SignupEmailScreenState extends ConsumerState<SignupEmailScreen> {
  final _email = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final auth = ref.watch(authProvider);
    final notifier = ref.read(authProvider.notifier);

    return Scaffold(
      body: FuturisticBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                l10n.authSignupEmailTitle,
                style: Theme.of(context).textTheme.displayMedium,
              ),
              const SizedBox(height: 20),
              GlassPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _email,
                      enabled: !auth.isSubmitting,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: l10n.authSignupEmailLabel,
                        errorText: auth.errorMessage == null
                            ? null
                            : resolveAuthErrorMessage(l10n, auth.errorMessage),
                        errorMaxLines: 2,
                      ),
                      onSubmitted: (email) =>
                          notifier.completeSignupEmail(email: email),
                    ),
                    const SizedBox(height: 16),
                    if (auth.isSubmitting) const LinearProgressIndicator(),
                    FilledButton(
                      onPressed: auth.isSubmitting
                          ? null
                          : () => notifier.completeSignupEmail(
                              email: _email.text,
                            ),
                      child: Text(l10n.continueLabel),
                    ),
                    TextButton(
                      onPressed: auth.isSubmitting
                          ? null
                          : () => notifier.completeSignupEmail(),
                      child: Text(l10n.skip),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
