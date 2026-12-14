import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:maekel/core/location/device_location.dart';
import 'package:maekel/features/ride/components/ride_map.dart';
import 'package:maekel/features/ride/providers/ride_providers.dart';
import 'package:maekel/features/ride/screens/ride_screen.dart';
import 'package:maekel/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final original = GeolocatorPlatform.instance;

  tearDown(() => GeolocatorPlatform.instance = original);

  test('ignores stale and coarse positions before using a fresh fix', () async {
    final platform = _LocationPlatform(
      Stream.fromIterable([
        _fix(9.01, age: const Duration(minutes: 2)),
        _fix(9.02, accuracy: 900),
        _fix(9.03),
      ]),
    );
    GeolocatorPlatform.instance = platform;

    expect((await getDeviceLatLng()).latitude, 9.03);
    expect(platform.permissionChecks, kIsWeb ? 0 : 1);
    expect(platform.permissionRequests, 0);
  });

  test('times out and stops watching when no usable fix arrives', () async {
    var cancelled = false;
    final positions = StreamController<Position>(
      onCancel: () => cancelled = true,
    );
    addTearDown(positions.close);
    GeolocatorPlatform.instance = _LocationPlatform(positions.stream);

    positions.add(_fix(9.03, accuracy: 900));
    await expectLater(getDeviceLatLng(), throwsA(_unavailable));
    expect(cancelled, true);
  });

  test(
    'reports permission errors separately from an unavailable fix',
    () async {
      GeolocatorPlatform.instance = _LocationPlatform(
        Stream.error(const PermissionDeniedException('Denied')),
      );
      await expectLater(
        getDeviceLatLng(),
        throwsA(
          isA<DeviceLocationException>().having(
            (e) => e.code,
            'code',
            kIsWeb ? DeviceLocationCode.blocked : DeviceLocationCode.denied,
          ),
        ),
      );
    },
  );

  testWidgets(
    'the Ride map shows current pickup while places are still loading',
    (tester) async {
      final positions = StreamController<Position>(sync: true);
      addTearDown(positions.close);
      final platform = _LocationPlatform(positions.stream);
      GeolocatorPlatform.instance = platform;
      final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, _) => const RideScreen())],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ridePlacesProvider.overrideWith((_) => const []),
            rideActiveTripProvider.overrideWith((_) => null),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pump();
      if (kIsWeb) {
        final button = find.widgetWithText(ActionChip, 'Use my location');
        expect(tester.widget<ActionChip>(button).onPressed, isNotNull);
        await tester.tap(button);
      }
      await tester.pump();
      await tester.pump();
      expect(platform.positionRequests, 1);
      positions.add(_fix(9.03));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();

      final map = tester.widget<RideMap>(find.byType(RideMap));
      expect(
        map.myLocation?.latitude,
        9.03,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      expect(map.pickupPoint, map.myLocation);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

final _unavailable = isA<DeviceLocationException>().having(
  (e) => e.code,
  'code',
  DeviceLocationCode.unavailable,
);

Position _fix(
  double latitude, {
  Duration age = Duration.zero,
  double accuracy = 20,
}) {
  return Position(
    latitude: latitude,
    longitude: 38.75,
    timestamp: DateTime.now().subtract(age),
    accuracy: accuracy,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

class _LocationPlatform extends GeolocatorPlatform {
  _LocationPlatform(this.positions);

  final Stream<Position> positions;
  int permissionChecks = 0;
  int permissionRequests = 0;
  int positionRequests = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> checkPermission() async {
    permissionChecks++;
    return LocationPermission.whileInUse;
  }

  @override
  Future<LocationPermission> requestPermission() async {
    permissionRequests++;
    return LocationPermission.whileInUse;
  }

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    positionRequests++;
    return positions;
  }
}
