import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:maekel/features/food/models/food_models.dart';
import 'package:maekel/features/food/providers/food_providers.dart';
import 'package:maekel/features/food/screens/food_ops_screen.dart';
import 'package:maekel/features/food/services/food_repository.dart';
import 'package:maekel/l10n/app_localizations.dart';

class _Repository extends InMemoryFoodRepository {
  String? reviewed;

  @override
  Future<FoodOpsBoard> getOpsBoard() async =>
      throw StateError('Board unavailable');

  @override
  Future<List<CustomerReport>> opsListReports({
    String status = 'pending',
  }) async => throw StateError('Reports unavailable');

  @override
  Future<List<FoodApplication>> opsListApplications({
    String status = 'pending',
  }) async => reviewed == null
      ? [
          const FoodApplication(
            id: 'application',
            kind: FoodApplicationKind.deliveryOrg,
            applicantUserId: 'owner',
            applicantPhone: '+251911111111',
            title: 'Delivery partner',
            subcity: 'Bole',
            status: FoodApplicationStatus.pending,
          ),
        ]
      : [];

  @override
  Future<void> opsApproveApplication(String id, {String? note}) async {
    reviewed = 'approved:$id';
  }

  @override
  Future<void> opsRejectApplication(
    String id, {
    String note = 'Rejected',
  }) async {
    reviewed = 'rejected:$id';
  }
}

void main() {
  for (final action in ['Approve', 'Reject']) {
    testWidgets('$action remains usable when reports and order board fail', (
      tester,
    ) async {
      final repo = _Repository();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, _) => const FoodOpsScreen())],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [foodRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp.router(
            // Match the production theme's full-width button constraints.
            theme: ThemeData(
              brightness: Brightness.dark,
              filledButtonTheme: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                ),
              ),
              outlinedButtonTheme: OutlinedButtonThemeData(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
              ),
            ),
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(action));
      await tester.tap(find.text(action));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        repo.reviewed,
        '${action == 'Approve' ? 'approved' : 'rejected'}:application',
      );
      expect(find.text('Delivery partner'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
