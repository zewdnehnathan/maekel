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
  Future<void> opsRejectApplication(String id) async {
    reviewed = 'rejected:$id';
  }

  @override
  Future<void> opsReturnApplication(String id, {required String note}) async {
    reviewed = 'returned:$id:$note';
  }
}

void main() {
  for (final action in ['Approve', 'Final reject']) {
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
      if (action == 'Final reject') {
        await tester.tap(find.text('Permanently reject'));
      }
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

  testWidgets('ops can return an application with a reason', (tester) async {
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
          theme: ThemeData(brightness: Brightness.dark),
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('+251911111111'), findsOneWidget);
    expect(find.text('No business licence image attached.'), findsOneWidget);
    await tester.ensureVisible(find.text('Request changes'));
    await tester.tap(find.text('Request changes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.byType(TextField).last,
      'Missing business licence',
    );
    await tester.tap(find.text('Send reason'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.reviewed, 'returned:application:Missing business licence');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
