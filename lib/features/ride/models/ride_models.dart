import 'package:latlong2/latlong.dart';

import '../../../l10n/app_localizations.dart';

enum TripStatus {
  quoting,
  requested,
  matching,
  assigned,
  arriving,
  arrived,
  inProgress,
  completed,
  cancelled,
}

class RidePlace {
  const RidePlace({
    required this.id,
    required this.name,
    required this.subcity,
    required this.lat,
    required this.lng,
    this.category,
  });

  final String id;
  final String name;
  final String subcity;
  final double lat;
  final double lng;
  final String? category;

  LatLng get point => LatLng(lat, lng);
}

/// Curated Addis Ababa destinations sourced from OpenStreetMap geocoding.
/// Keep this fallback catalog aligned with the ride-service seed data.
const kAddisRidePlaces = <RidePlace>[
  RidePlace(
    id: 'p-bole',
    name: 'Bole Atlas',
    subcity: 'Bole',
    lat: 8.9978,
    lng: 38.7869,
  ),
  RidePlace(
    id: 'p-airport',
    name: 'Bole International Airport',
    subcity: 'Bole',
    lat: 8.9791887,
    lng: 38.7965793,
  ),
  RidePlace(
    id: 'p-edna-mall',
    name: 'Edna Mall',
    subcity: 'Bole',
    lat: 8.9974843,
    lng: 38.7869305,
  ),
  RidePlace(
    id: 'p-cmc',
    name: 'CMC Michael',
    subcity: 'Yeka',
    lat: 9.0231348,
    lng: 38.8409685,
  ),
  RidePlace(
    id: 'p-piassa',
    name: 'Piassa',
    subcity: 'Arada',
    lat: 9.033,
    lng: 38.752,
  ),
  RidePlace(
    id: 'p-mexico',
    name: 'Mexico Square',
    subcity: 'Lideta',
    lat: 9.0103817,
    lng: 38.7444829,
  ),
  RidePlace(
    id: 'p-sarbet',
    name: 'Sarbet',
    subcity: 'Nifas Silk',
    lat: 8.9806,
    lng: 38.7578,
  ),
  RidePlace(
    id: 'p-meskel-square',
    name: 'Meskel Square',
    subcity: 'Kirkos',
    lat: 9.0102293,
    lng: 38.7606309,
  ),
  RidePlace(
    id: 'p-addis-stadium',
    name: 'Addis Ababa Stadium',
    subcity: 'Kirkos',
    lat: 9.0133411,
    lng: 38.7564184,
  ),
  RidePlace(
    id: 'p-national-museum',
    name: 'National Museum of Ethiopia',
    subcity: 'Arada',
    lat: 9.0379782,
    lng: 38.7618606,
  ),
  RidePlace(
    id: 'p-holy-trinity',
    name: 'Holy Trinity Cathedral',
    subcity: 'Arada',
    lat: 9.0308012,
    lng: 38.7664911,
  ),
  RidePlace(
    id: 'p-unity-park',
    name: 'Unity Park',
    subcity: 'Arada',
    lat: 9.0245451,
    lng: 38.7630151,
  ),
  RidePlace(
    id: 'p-entoto-park',
    name: 'Entoto Park',
    subcity: 'Gulele',
    lat: 9.0854496,
    lng: 38.7371907,
  ),
  RidePlace(
    id: 'p-merkato',
    name: 'Merkato',
    subcity: 'Addis Ketema',
    lat: 9.0312817,
    lng: 38.7375631,
  ),
  RidePlace(
    id: 'p-au-headquarters',
    name: 'African Union Headquarters',
    subcity: 'Kirkos',
    lat: 9.0009975,
    lng: 38.7421283,
  ),
  RidePlace(
    id: 'p-uneca',
    name: 'UNECA Headquarters',
    subcity: 'Kirkos',
    lat: 9.0146819,
    lng: 38.764534,
  ),
  RidePlace(
    id: 'p-national-palace',
    name: 'National Palace',
    subcity: 'Kirkos',
    lat: 9.0162752,
    lng: 38.7604062,
  ),
  RidePlace(
    id: 'p-hilton',
    name: 'Hilton Addis Ababa',
    subcity: 'Kirkos',
    lat: 9.0187247,
    lng: 38.7650277,
  ),
  RidePlace(
    id: 'p-skylight',
    name: 'Skylight Hotel',
    subcity: 'Kirkos',
    lat: 9.0214482,
    lng: 38.7648187,
  ),
  RidePlace(
    id: 'p-megenagna',
    name: 'Megenagna',
    subcity: 'Yeka',
    lat: 9.0196149,
    lng: 38.8016732,
  ),
  RidePlace(
    id: 'p-shola-market',
    name: 'Shola Market',
    subcity: 'Yeka',
    lat: 9.0235011,
    lng: 38.7942006,
  ),
  RidePlace(
    id: 'p-summit-medhanealem',
    name: 'Summit Medhanealem Church',
    subcity: 'Yeka',
    lat: 9.0017043,
    lng: 38.8401633,
  ),
  RidePlace(
    id: 'p-lafto',
    name: 'Lafto',
    subcity: 'Nifas Silk',
    lat: 8.9470577,
    lng: 38.7443279,
  ),
  RidePlace(
    id: 'p-ayat',
    name: 'Ayat',
    subcity: 'Yeka',
    lat: 9.0345734,
    lng: 38.8460555,
  ),
];

class RideDriver {
  const RideDriver({
    required this.id,
    required this.name,
    required this.rating,
    required this.plate,
    required this.carModel,
    required this.photoHint,
    required this.phoneE164,
    this.lat,
    this.lng,
    this.isOnline = false,
    this.isApproved = false,
    this.vehicleColor,
    this.profileRevision = 0,
    this.locationObservedAt,
  });

  final String id;
  final String name;
  final double rating;
  final String plate;
  final String carModel;
  final String photoHint;
  final String phoneE164;
  final double? lat;
  final double? lng;
  final bool isOnline;
  final bool isApproved;
  final String? vehicleColor;
  final int profileRevision;
  final DateTime? locationObservedAt;

  LatLng? get point =>
      lat == null ||
          lng == null ||
          (locationObservedAt != null &&
              DateTime.now().difference(locationObservedAt!) >
                  const Duration(seconds: 40))
      ? null
      : LatLng(lat!, lng!);
}

class FareQuote {
  const FareQuote({
    required this.id,
    required this.pickupId,
    required this.dropoffId,
    required this.vehicleClass,
    required this.totalEtb,
    required this.etaMinutes,
    required this.createdAt,
    this.distanceKm,
    this.baseEtb,
    this.perKmEtb,
    this.expiresAt,
    this.routePoints = const [],
  });

  final String id;
  final String pickupId;
  final String dropoffId;
  final String vehicleClass;
  final int totalEtb;
  final int etaMinutes;
  final DateTime createdAt;
  final double? distanceKm;
  final int? baseEtb;
  final double? perKmEtb;
  final DateTime? expiresAt;
  final List<LatLng> routePoints;
}

class RideFareConfig {
  const RideFareConfig({
    required this.baseEtb,
    required this.perKmEtb,
    required this.minFareEtb,
    required this.offerRadiusKm,
    required this.etaBaseMin,
    required this.etaMinPerKm,
    this.vehicleClass = 'Economy',
  });

  final int baseEtb;
  final double perKmEtb;
  final int minFareEtb;
  final double offerRadiusKm;
  final double etaBaseMin;
  final double etaMinPerKm;
  final String vehicleClass;
}

class RideTrip {
  const RideTrip({
    required this.id,
    required this.passengerId,
    required this.pickupId,
    required this.dropoffId,
    required this.fareEtb,
    required this.vehicleClass,
    required this.status,
    required this.createdAt,
    this.driverId,
    this.passengerRating,
    this.completedAt,
    this.cashReceivedAt,
    this.etaMinutes,
    this.offerExpiresAt,
    this.cancelReason,
    this.pickupLat,
    this.pickupLng,
    this.dropoffLat,
    this.dropoffLng,
    this.distanceKm,
    this.routePoints = const [],
  });

  final String id;
  final String passengerId;
  final String pickupId;
  final String dropoffId;
  final int fareEtb;
  final String vehicleClass;
  final TripStatus status;
  final DateTime createdAt;
  final String? driverId;
  final int? passengerRating;
  final DateTime? completedAt;
  final DateTime? cashReceivedAt;
  final int? etaMinutes;
  final DateTime? offerExpiresAt;
  final String? cancelReason;
  final double? pickupLat;
  final double? pickupLng;
  final double? dropoffLat;
  final double? dropoffLng;
  final double? distanceKm;
  final List<LatLng> routePoints;

  bool get canCancel =>
      status == TripStatus.requested ||
      status == TripStatus.matching ||
      status == TripStatus.assigned ||
      status == TripStatus.arriving;

  bool get wasNoDriver =>
      status == TripStatus.cancelled &&
      (cancelReason == 'no_driver' ||
          (cancelReason?.startsWith('no_driver') ?? false));

  LatLng? get pickupPoint => pickupLat == null || pickupLng == null
      ? null
      : LatLng(pickupLat!, pickupLng!);

  LatLng? get dropoffPoint => dropoffLat == null || dropoffLng == null
      ? null
      : LatLng(dropoffLat!, dropoffLng!);

  RideTrip copyWith({
    TripStatus? status,
    String? driverId,
    int? passengerRating,
    DateTime? completedAt,
    int? etaMinutes,
    DateTime? offerExpiresAt,
    String? cancelReason,
    bool clearOfferExpiresAt = false,
  }) {
    return RideTrip(
      id: id,
      passengerId: passengerId,
      pickupId: pickupId,
      dropoffId: dropoffId,
      fareEtb: fareEtb,
      vehicleClass: vehicleClass,
      status: status ?? this.status,
      createdAt: createdAt,
      driverId: driverId ?? this.driverId,
      passengerRating: passengerRating ?? this.passengerRating,
      completedAt: completedAt ?? this.completedAt,
      cashReceivedAt: cashReceivedAt,
      etaMinutes: etaMinutes ?? this.etaMinutes,
      offerExpiresAt: clearOfferExpiresAt
          ? null
          : (offerExpiresAt ?? this.offerExpiresAt),
      cancelReason: cancelReason ?? this.cancelReason,
      pickupLat: pickupLat,
      pickupLng: pickupLng,
      dropoffLat: dropoffLat,
      dropoffLng: dropoffLng,
      distanceKm: distanceKm,
      routePoints: routePoints,
    );
  }
}

class DriverEarningsToday {
  const DriverEarningsToday({required this.totalEtb, required this.trips});

  final int totalEtb;
  final List<RideTrip> trips;
}

/// Addis Ababa service area used for Ride geofencing.
bool isInRideServiceArea(LatLng point) {
  return point.latitude >= 8.83 &&
      point.latitude <= 9.15 &&
      point.longitude >= 38.62 &&
      point.longitude <= 39.0;
}

class DriverSession {
  const DriverSession({
    required this.driverId,
    required this.isOnline,
    required this.isApproved,
  });

  final String driverId;
  final bool isOnline;
  final bool isApproved;

  DriverSession copyWith({bool? isOnline, bool? isApproved}) {
    return DriverSession(
      driverId: driverId,
      isOnline: isOnline ?? this.isOnline,
      isApproved: isApproved ?? this.isApproved,
    );
  }
}

extension TripStatusLabel on TripStatus {
  /// English fallback (logs / non-UI). Prefer [localized] in widgets.
  String get label {
    switch (this) {
      case TripStatus.quoting:
        return 'Quote';
      case TripStatus.requested:
        return 'Requested';
      case TripStatus.matching:
        return 'Finding driver';
      case TripStatus.assigned:
        return 'Driver assigned';
      case TripStatus.arriving:
        return 'Driver arriving';
      case TripStatus.arrived:
        return 'Driver arrived';
      case TripStatus.inProgress:
        return 'On trip';
      case TripStatus.completed:
        return 'Completed';
      case TripStatus.cancelled:
        return 'Cancelled';
    }
  }

  String localized(AppLocalizations l10n) {
    switch (this) {
      case TripStatus.quoting:
        return l10n.rideStatusQuote;
      case TripStatus.requested:
        return l10n.rideStatusRequested;
      case TripStatus.matching:
        return l10n.rideStatusMatching;
      case TripStatus.assigned:
        return l10n.rideStatusAssigned;
      case TripStatus.arriving:
        return l10n.rideStatusArriving;
      case TripStatus.arrived:
        return l10n.rideStatusArrived;
      case TripStatus.inProgress:
        return l10n.rideStatusInProgress;
      case TripStatus.completed:
        return l10n.rideStatusCompleted;
      case TripStatus.cancelled:
        return l10n.rideStatusCancelled;
    }
  }
}

/// Rough Addis center used when no places are selected yet.
const LatLng kAddisCenter = LatLng(9.03, 38.75);

enum RideMisconductStatus { pending, warned, suspended, ignored }

class RideMisconductReport {
  const RideMisconductReport({
    required this.id,
    required this.tripId,
    required this.reporterUserId,
    required this.reporterRole,
    required this.accusedUserId,
    required this.reason,
    required this.status,
    this.note,
    this.reviewNote,
    this.createdAt,
    this.priority = 'normal',
  });

  final String id;
  final String tripId;
  final String reporterUserId;
  final String reporterRole;
  final String accusedUserId;
  final String reason;
  final RideMisconductStatus status;
  final String? note;
  final String? reviewNote;
  final DateTime? createdAt;
  final String priority;
}
