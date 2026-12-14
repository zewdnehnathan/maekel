import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../features/ride/models/ride_models.dart';

enum DeviceLocationCode { turnOn, denied, blocked, unavailable, noPickupPlaces }

class DeviceLocationException implements Exception {
  DeviceLocationException(this.code);

  final DeviceLocationCode code;

  @override
  String toString() => code.name;
}

const _locationTimeout = Duration(seconds: 15);

LocationSettings _nativeLocationSettings() {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        forceLocationManager: false,
        timeLimit: _locationTimeout,
      );
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
      return AppleSettings(
        accuracy: LocationAccuracy.best,
        activityType: ActivityType.other,
        distanceFilter: 0,
        timeLimit: _locationTimeout,
      );
    default:
      return LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        timeLimit: _locationTimeout,
      );
  }
}

Future<void> _requireNativeLocationPermission() async {
  final serviceOn = await Geolocator.isLocationServiceEnabled();
  if (!serviceOn) {
    throw DeviceLocationException(DeviceLocationCode.turnOn);
  }

  var permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
  }
  if (permission == LocationPermission.denied) {
    throw DeviceLocationException(DeviceLocationCode.denied);
  }
  if (permission == LocationPermission.deniedForever) {
    throw DeviceLocationException(DeviceLocationCode.blocked);
  }
}

/// Returns a recent device fix suitable for setting a pickup pin.
Future<LatLng> getDeviceLatLng() async {
  try {
    if (!kIsWeb) await _requireNativeLocationPermission();
    // The browser prompts during the location request. Its separate permission
    // helper also requests a position and can wait without the app's deadline.
    final position = await Geolocator.getPositionStream(
      locationSettings: kIsWeb
          ? WebSettings(
              accuracy: LocationAccuracy.high,
              maximumAge: Duration.zero,
            )
          : _nativeLocationSettings(),
    ).where(_isUsableFix).timeout(_locationTimeout).first;
    return LatLng(position.latitude, position.longitude);
  } on DeviceLocationException {
    rethrow;
  } on PermissionDeniedException {
    throw DeviceLocationException(
      kIsWeb ? DeviceLocationCode.blocked : DeviceLocationCode.denied,
    );
  } on LocationServiceDisabledException {
    throw DeviceLocationException(DeviceLocationCode.turnOn);
  } catch (_) {
    throw DeviceLocationException(DeviceLocationCode.unavailable);
  }
}

bool _isUsableFix(Position position) {
  final age = DateTime.now().difference(position.timestamp);
  return age <= const Duration(seconds: 45) &&
      position.accuracy > 0 &&
      position.accuracy <= 500 &&
      position.latitude.isFinite &&
      position.longitude.isFinite;
}

RidePlace nearestPlace(LatLng point, List<RidePlace> places) {
  if (places.isEmpty) {
    throw DeviceLocationException(DeviceLocationCode.noPickupPlaces);
  }
  const distance = Distance();
  RidePlace best = places.first;
  var bestMeters = distance(point, best.point);
  for (final place in places.skip(1)) {
    final meters = distance(point, place.point);
    if (meters < bestMeters) {
      best = place;
      bestMeters = meters;
    }
  }
  return best;
}
