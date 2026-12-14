import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

Future<Position> firstDriverPosition() async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    throw StateError('Turn on location to receive ride offers.');
  }
  var permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
  }
  if (permission == LocationPermission.denied ||
      permission == LocationPermission.deniedForever) {
    throw StateError('Allow location to receive ride offers.');
  }
  final settings = kIsWeb
      ? WebSettings(
          accuracy: LocationAccuracy.high,
          maximumAge: Duration.zero,
          timeLimit: const Duration(seconds: 15),
        )
      : const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        );
  return Geolocator.getCurrentPosition(locationSettings: settings);
}

Stream<Position> driverPositions() {
  if (kIsWeb) {
    return Geolocator.getPositionStream(
      locationSettings: WebSettings(
        accuracy: LocationAccuracy.high,
        maximumAge: Duration.zero,
      ),
    );
  }
  final settings = switch (defaultTargetPlatform) {
    TargetPlatform.android => AndroidSettings(
      accuracy: LocationAccuracy.high,
      intervalDuration: const Duration(seconds: 5),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'Maekel Ride',
        notificationText: 'Location sharing is active for Ride dispatch.',
        setOngoing: true,
      ),
    ),
    TargetPlatform.iOS => AppleSettings(
      accuracy: LocationAccuracy.bestForNavigation,
      activityType: ActivityType.automotiveNavigation,
      showBackgroundLocationIndicator: true,
      allowBackgroundLocationUpdates: true,
    ),
    _ => const LocationSettings(accuracy: LocationAccuracy.high),
  };
  return Geolocator.getPositionStream(locationSettings: settings);
}
