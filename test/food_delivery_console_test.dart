import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:maekel/features/food/models/food_models.dart';
import 'package:maekel/features/food/providers/food_providers.dart';
import 'package:maekel/features/food/screens/food_delivery_console_screen.dart';
import 'package:maekel/features/food/services/food_repository.dart';
import 'package:maekel/l10n/app_localizations.dart';

class _FleetRepository extends InMemoryFoodRepository {
  String? added;

  @override
  Future<DeliveryMember> addDeliveryMember(String phone) async {
    added = phone;
    return DeliveryMember(riderUserId: 'rider', phone: phone);
  }
}

void main() {
  testWidgets('fleet owner can see and use Add personnel on a phone', (
    tester,
  ) async {
    final repo = _FleetRepository();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const FoodDeliveryConsoleScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [foodRepositoryProvider.overrideWithValue(repo)],
        child: MaterialApp.router(
          theme: ThemeData(
            brightness: Brightness.dark,
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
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
    expect(find.text('DELIVERY PERSONNEL (0)'), findsOneWidget);
    expect(find.text('Rider phone (9 digits)'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);
    expect(tester.getSize(find.text('Add')).width, greaterThan(20));
    expect(tester.widget<Text>(find.text('Add')).softWrap, isFalse);
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.widgetWithText(TextField, 'Rider phone (9 digits)'),
      '900000012',
    );
    await tester.tap(find.text('Add'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.added, '900000012');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
