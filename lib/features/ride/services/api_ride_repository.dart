import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'driver_position.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../models/ride_models.dart';
import 'ride_repository.dart';

/// HTTP ride repo with an in-memory cache seeded from gateway catalogs.
class ApiRideRepository implements RideRepository {
  ApiRideRepository(this._client) {
    _seedLocalCatalog();
    unawaited(refreshCatalog());
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_pollActive());
    });
  }

  final ApiClient _client;
  final _controller = StreamController<void>.broadcast();
  Timer? _poll;

  final List<RidePlace> _places = [];
  final List<RideDriver> _drivers = [];
  final List<RideTrip> _trips = [];
  DriverSession? _driverSession;
  String? _userId;
  int _generation = 0;
  bool _polling = false;
  bool _publishing = false;
  bool _trackRequested = false;
  bool _driverMode = false;
  DateTime? _nextIdlePoll;
  DateTime? _lastFixSent;
  StreamSubscription<Position>? _tracking;
  List<RideTrip> _offers = const [];
  Map<String, String>? _historyCursor;
  bool _historyLoaded = false;
  bool _loadingHistory = false;
  String? _driverHistoryCursor;
  bool _driverHistoryLoading = false;
  bool _driverHistoryInitialized = false;
  final List<RideTrip> _driverHistory = [];
  String? _opsDriversCursor;
  String? _opsTripsCursor;
  String? _opsReportsCursor;
  bool _opsDriversInitialized = false;
  bool _opsTripsInitialized = false;
  bool _opsReportsInitialized = false;
  bool _opsDriversLoading = false;
  bool _opsTripsLoading = false;
  bool _opsReportsLoading = false;
  final List<RideDriver> _opsDrivers = [];
  final List<RideTrip> _opsTrips = [];
  final List<RideMisconductReport> _opsReports = [];
  bool get hasMoreHistory => _historyLoaded && _historyCursor != null;

  void dispose() {
    _poll?.cancel();
    clearAuthed();
    _controller.close();
  }

  void _notify() {
    if (!_controller.isClosed) _controller.add(null);
  }

  void clearAuthed() {
    _generation++;
    _userId = null;
    _driverMode = false;
    _trackRequested = false;
    _stopTracking();
    _driverSession = null;
    _nextIdlePoll = null;
    _offers = const [];
    _historyCursor = null;
    _historyLoaded = false;
    _loadingHistory = false;
    _drivers.clear();
    _trips.clear();
    _driverHistoryCursor = null;
    _driverHistoryInitialized = false;
    _driverHistory.clear();
    _opsDriversCursor = null;
    _opsTripsCursor = null;
    _opsReportsCursor = null;
    _opsDriversInitialized = false;
    _opsTripsInitialized = false;
    _opsReportsInitialized = false;
    _opsDrivers.clear();
    _opsTrips.clear();
    _opsReports.clear();
    _notify();
  }

  Future<void> refreshCatalog() async {
    try {
      final raw = await _client.get('/v1/ride/places') as Map<String, dynamic>;
      _places
        ..clear()
        ..addAll(
          (raw['items'] as List).cast<Map<String, dynamic>>().map(_parsePlace),
        );
      _notify();
    } catch (_) {}
  }

  Future<void> refreshAuthed(String userId) async {
    if (_userId != userId) {
      clearAuthed();
      _userId = userId;
    }
    await _pollActive(force: true);
  }

  Future<void> loadHistory({bool more = false}) async {
    if (_userId == null || _loadingHistory || (more && _historyCursor == null))
      return;
    _loadingHistory = true;
    final generation = _generation;
    try {
      final raw = await _client.get(
        '/v1/ride/trips',
        auth: true,
        query: more ? _historyCursor : null,
      ) as Map<String, dynamic>;
      if (_generation != generation) return;
      for (final value in (raw['items'] as List).cast<Map<String, dynamic>>()) {
        _upsertTrip(_parseTrip(value), notify: false);
      }
      _historyLoaded = true;
      final cursor = raw['next'] as Map<String, dynamic>?;
      _historyCursor = cursor?.map(
        (key, value) => MapEntry(key, value.toString()),
      );
      _notify();
    } finally {
      if (_generation == generation) _loadingHistory = false;
    }
  }

  Future<RideTrip?> loadTrip(String id) async {
    final generation = _generation;
    final raw = await _client.get(
      '/v1/ride/trips/$id',
      auth: true,
    ) as Map<String, dynamic>;
    if (_generation != generation) return null;
    final trip = _upsertTrip(_parseTrip(raw));
    if (trip.passengerId == _userId)
      await _loadDriver(trip.driverId, generation);
    return trip;
  }

  Future<void> enableDriverMode() async {
    _driverMode = true;
    await _pollActive(force: true);
  }

  Future<List<RideTrip>> loadDriverHistory() async {
    final raw = await _client.get(
      '/v1/ride/driver/history',
      auth: true,
      query: {'limit': '30'},
    ) as Map<String, dynamic>;
    final items = (raw['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseTrip)
        .toList();
    final ids = items.map((trip) => trip.id).toSet();
    final old = List<RideTrip>.of(_driverHistory);
    _driverHistory
      ..clear()
      ..addAll(items)
      ..addAll(old.where((trip) => !ids.contains(trip.id)));
    if (!_driverHistoryInitialized) {
      _driverHistoryCursor = raw['next'] as String?;
      _driverHistoryInitialized = true;
    }
    return List.unmodifiable(_driverHistory);
  }

  bool get hasMoreDriverHistory => _driverHistoryCursor != null;
  Future<List<RideTrip>> loadMoreDriverHistory() async {
    final cursor = _driverHistoryCursor;
    if (cursor == null || _driverHistoryLoading)
      return List.unmodifiable(_driverHistory);
    _driverHistoryLoading = true;
    try {
      final raw = await _client.get(
        '/v1/ride/driver/history',
        auth: true,
        query: {'limit': '30', 'cursor': cursor},
      ) as Map<String, dynamic>;
      final items = (raw['items'] as List)
          .cast<Map<String, dynamic>>()
          .map(_parseTrip)
          .toList();
      final ids = _driverHistory.map((trip) => trip.id).toSet();
      _driverHistory.addAll(items.where((trip) => !ids.contains(trip.id)));
      _driverHistoryCursor = raw['next'] as String?;
      _notify();
      return List.unmodifiable(_driverHistory);
    } finally {
      _driverHistoryLoading = false;
    }
  }

  void leaveDriverMode() {
    _driverMode = false;
  }

  Future<void> _pollActive({bool force = false}) async {
    final userId = _userId;
    if (_polling || userId == null) return;
    final previous = getActiveTripForPassenger(userId);
    if (!force &&
        previous == null &&
        !_driverMode &&
        !_trackRequested &&
        (_nextIdlePoll?.isAfter(DateTime.now()) ?? false))
      return;
    _nextIdlePoll = DateTime.now().add(const Duration(seconds: 30));
    _polling = true;
    final generation = _generation;
    try {
      final active = await _client.get('/v1/ride/trips/active', auth: true);
      if (_generation != generation) return;
      if (active is Map<String, dynamic>) {
        final trip = _upsertTrip(_parseTrip(active), notify: false);
        await _loadDriver(trip.driverId, generation);
      } else if (previous != null) {
        await loadTrip(previous.id);
      }
      if (_generation != generation) return;
      if (_driverMode || _trackRequested) {
        final raw = await _client.get(
          '/v1/ride/driver/me',
          auth: true,
        ) as Map<String, dynamic>;
        if (_generation != generation) return;
        _cacheOwnDriver(raw);
        final active = await _client.get('/v1/ride/driver/active', auth: true);
        if (_generation != generation) return;
        final prior = getActiveTripForDriver(raw['id'] as String);
        if (active is Map<String, dynamic>) {
          _upsertTrip(_parseTrip(active), notify: false);
        } else if (prior != null) {
          try {
            await loadTrip(prior.id);
          } on ApiException catch (error) {
            if (error.statusCode != 404) rethrow;
            if (_generation == generation)
              _trips.removeWhere((trip) => trip.id == prior.id);
          }
        }
        if (_generation != generation) return;
        final offers = _driverMode && _driverSession?.isOnline == true
            ? await _client.get('/v1/ride/driver/offers', auth: true)
                  as Map<String, dynamic>
            : null;
        if (_generation != generation) return;
        _offers = ((offers?['items'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map(_parseTrip)
            .toList();
      }
      _notify();
    } catch (_) {
      if (_generation == generation && previous?.driverId != null) {
        _drivers.removeWhere((driver) => driver.id == previous!.driverId);
        _notify();
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _loadDriver(String? id, int generation) async {
    if (id == null) return;
    try {
      final raw = await _client.get(
        '/v1/ride/drivers/$id',
        auth: true,
      ) as Map<String, dynamic>;
      if (_generation != generation) return;
      _drivers.removeWhere((driver) => driver.id == id);
      _drivers.add(_parseDriver(raw));
    } catch (_) {
      if (_generation == generation)
        _drivers.removeWhere((driver) => driver.id == id);
    }
    _notify();
  }

  void _cacheOwnDriver(Map<String, dynamic> raw) {
    final driver = _parseDriver(raw);
    _driverSession = DriverSession(
      driverId: driver.id,
      isOnline: driver.isOnline,
      isApproved: driver.isApproved,
    );
    _drivers.removeWhere((item) => item.id == driver.id);
    _drivers.add(driver);
    if (!driver.isApproved || raw['onlineRequested'] != true) {
      _trackRequested = false;
      _stopTracking();
    }
  }

  void _stopTracking() {
    final stream = _tracking;
    _tracking = null;
    _lastFixSent = null;
    if (stream != null) unawaited(stream.cancel());
  }

  void _startTracking() {
    _tracking ??= driverPositions().listen(
      (position) async {
        if (_publishing ||
            !_trackRequested ||
            (_lastFixSent != null &&
                DateTime.now().difference(_lastFixSent!) <
                    const Duration(seconds: 4)))
          return;
        _publishing = true;
        try {
          await _postDriverLocation(position);
          _lastFixSent = DateTime.now();
        } catch (_) {
          // The server expires availability and live tracking when fixes stop arriving.
        } finally {
          _publishing = false;
        }
      },
      onError: (Object _) => _stopTracking(),
      onDone: _stopTracking,
    );
  }

  @override
  Stream<void> get changes => _controller.stream;

  @override
  List<RidePlace> getPlaces() => List.unmodifiable(_places);

  @override
  RidePlace? getPlace(String id) {
    for (final p in _places) {
      if (p.id == id) return p;
    }
    return null;
  }

  @override
  RideDriver? getDriver(String id) {
    for (final d in _drivers) {
      if (d.id == id) return d;
    }
    return null;
  }

  @override
  Future<FareQuote> getQuote({
    required String pickupId,
    required String dropoffId,
    required double pickupLat,
    required double pickupLng,
    required double dropoffLat,
    required double dropoffLng,
  }) async {
    final raw = await _client.post(
      '/v1/ride/quotes',
      auth: true,
      body: {
        'pickupId': pickupId,
        'dropoffId': dropoffId,
        'pickupLat': pickupLat,
        'pickupLng': pickupLng,
        'dropoffLat': dropoffLat,
        'dropoffLng': dropoffLng,
      },
    ) as Map<String, dynamic>;
    final breakdown = raw['breakdown'] as Map<String, dynamic>?;
    return FareQuote(
      id: raw['id'] as String,
      pickupId: raw['pickupId'] as String,
      dropoffId: raw['dropoffId'] as String,
      vehicleClass: raw['vehicleClass'] as String,
      totalEtb: (raw['totalEtb'] as num).toInt(),
      etaMinutes: (raw['etaMinutes'] as num).toInt(),
      createdAt: DateTime.now(),
      expiresAt: DateTime.tryParse('${raw['expiresAt']}'),
      routePoints: _parseRoute(raw['routePoints']),
      distanceKm: (raw['distanceKm'] as num?)?.toDouble(),
      baseEtb: (breakdown?['baseEtb'] as num?)?.toInt(),
      perKmEtb: (breakdown?['perKmEtb'] as num?)?.toDouble(),
    );
  }

  @override
  Future<RideTrip> requestTrip({
    required String passengerId,
    required FareQuote quote,
  }) async {
    final raw = await _client.post(
      '/v1/ride/trips',
      auth: true,
      body: {'quoteId': quote.id},
      headers: {'Idempotency-Key': quote.id},
    ) as Map<String, dynamic>;
    final trip = _parseTrip(raw);
    _upsertTrip(trip);
    return trip;
  }

  @override
  RideTrip? getTrip(String id) {
    for (final t in _trips) {
      if (t.id == id) return t;
    }
    return null;
  }

  @override
  RideTrip? getActiveTripForPassenger(String passengerId) {
    for (final t in _trips) {
      if (t.passengerId == passengerId &&
          t.status != TripStatus.completed &&
          t.status != TripStatus.cancelled) {
        return t;
      }
    }
    return null;
  }

  @override
  List<RideTrip> getTripsForPassenger(String passengerId) {
    final list = _trips.where((t) => t.passengerId == passengerId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  Future<RideTrip> cancelTrip(String tripId) async {
    final raw = await _client.post(
      '/v1/ride/trips/$tripId/cancel',
      auth: true,
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  @override
  Future<RideTrip> rateTrip(String tripId, int stars) async {
    final raw = await _client.post(
      '/v1/ride/trips/$tripId/rate',
      auth: true,
      body: {'stars': stars},
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  @override
  DriverSession getDriverSession(String userId) {
    return _driverSession ??
        DriverSession(
          driverId: 'drv-user-$userId',
          isOnline: false,
          isApproved: false,
        );
  }

  @override
  Future<DriverSession> setDriverOnline(String userId, bool online) async {
    final generation = _generation;
    if (online) {
      final fix = await firstDriverPosition();
      if (_generation != generation) throw StateError('Session changed');
      await _postDriverLocation(fix);
    }
    final raw = await _client.post(
      '/v1/ride/driver/online',
      auth: true,
      body: {'online': online},
    ) as Map<String, dynamic>;
    if (_generation != generation) throw StateError('Session changed');
    _cacheOwnDriver(raw);
    _trackRequested = online;
    if (online) _startTracking();
    _notify();
    return _driverSession!;
  }

  @override
  List<RideTrip> getOpenOffersForDriver(String driverId) => _offers;

  @override
  RideTrip? getActiveTripForDriver(String driverId) {
    for (final t in _trips) {
      if (t.driverId == driverId &&
          t.status != TripStatus.completed &&
          t.status != TripStatus.cancelled &&
          t.status != TripStatus.requested &&
          t.status != TripStatus.matching) {
        return t;
      }
    }
    return null;
  }

  @override
  Future<RideTrip> acceptOffer(String tripId, String driverId) async {
    final raw = await _client.post(
      '/v1/ride/driver/trips/$tripId/accept',
      auth: true,
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  @override
  Future<RideTrip> driverAdvance(String tripId) async {
    final raw = await _client.post(
      '/v1/ride/driver/trips/$tripId/advance',
      auth: true,
      body: {'expectedStatus': getTrip(tripId)?.status.name},
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  @override
  Future<RideTrip> confirmCash(String tripId) async {
    final raw = await _client.post(
      '/v1/ride/driver/trips/$tripId/confirm-cash',
      auth: true,
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  @override
  Future<DriverEarningsToday> getDriverEarningsToday(String driverId) async {
    final raw = await _client.get(
      '/v1/ride/driver/earnings/today',
      auth: true,
    ) as Map<String, dynamic>;
    final trips = ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseTrip)
        .toList();
    for (final t in trips) {
      _upsertTrip(t, notify: false);
    }
    _notify();
    return DriverEarningsToday(
      totalEtb: (raw['totalEtb'] as num?)?.toInt() ?? 0,
      trips: trips,
    );
  }

  @override
  Future<RideTrip> reportTripProblem({
    required String tripId,
    required String reason,
    String? note,
  }) async {
    final raw = await _client.post(
      '/v1/ride/driver/trips/$tripId/report',
      auth: true,
      body: {
        'reason': reason,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    ) as Map<String, dynamic>;
    return _upsertTrip(_parseTrip(raw));
  }

  RideTrip _upsertTrip(RideTrip trip, {bool notify = true}) {
    final idx = _trips.indexWhere((t) => t.id == trip.id);
    if (idx >= 0) {
      _trips[idx] = trip;
    } else {
      _trips.insert(0, trip);
    }
    if (notify) _notify();
    return trip;
  }

  void _seedLocalCatalog() {
    _places.addAll(kAddisRidePlaces);
  }

  RidePlace _parsePlace(Map<String, dynamic> j) {
    return RidePlace(
      id: j['id'] as String,
      name: j['name'] as String,
      subcity: j['subcity'] as String,
      lat: (j['lat'] as num?)?.toDouble() ?? kAddisCenter.latitude,
      lng: (j['lng'] as num?)?.toDouble() ?? kAddisCenter.longitude,
      category: j['category'] as String?,
    );
  }

  RideDriver _parseDriver(Map<String, dynamic> j) {
    return RideDriver(
      id: j['id'] as String,
      name: j['name'] as String,
      rating: (j['rating'] as num).toDouble(),
      plate: j['plate'] as String,
      carModel: j['carModel'] as String,
      photoHint: j['photoHint'] as String,
      phoneE164: j['phoneE164'] as String? ?? '',
      vehicleColor: j['vehicleColor'] as String?,
      profileRevision: (j['profileRevision'] as num?)?.toInt() ?? 0,
      locationObservedAt: DateTime.tryParse('${j['locationObservedAt']}'),
      lat: (j['lat'] as num?)?.toDouble(),
      lng: (j['lng'] as num?)?.toDouble(),
      isOnline: j['isOnline'] as bool? ?? false,
      isApproved: j['isApproved'] as bool? ?? false,
    );
  }

  RideTrip _parseTrip(Map<String, dynamic> j) {
    return RideTrip(
      id: j['id'] as String,
      passengerId: j['passengerId'] as String,
      pickupId: j['pickupId'] as String,
      dropoffId: j['dropoffId'] as String,
      fareEtb: (j['fareEtb'] as num).toInt(),
      vehicleClass: j['vehicleClass'] as String,
      status: TripStatus.values.byName(j['status'] as String),
      createdAt: DateTime.parse(j['createdAt'].toString()),
      driverId: j['driverId'] as String?,
      passengerRating: (j['passengerRating'] as num?)?.toInt(),
      completedAt: j['completedAt'] == null
          ? null
          : DateTime.parse(j['completedAt'].toString()),
      cashReceivedAt: DateTime.tryParse('${j['cashReceivedAt']}'),
      etaMinutes: (j['etaMinutes'] as num?)?.toInt(),
      offerExpiresAt: j['offerExpiresAt'] == null
          ? null
          : DateTime.tryParse(j['offerExpiresAt'].toString()),
      cancelReason: j['cancelReason'] as String?,
      pickupLat: (j['pickupLat'] as num?)?.toDouble(),
      pickupLng: (j['pickupLng'] as num?)?.toDouble(),
      dropoffLat: (j['dropoffLat'] as num?)?.toDouble(),
      dropoffLng: (j['dropoffLng'] as num?)?.toDouble(),
      distanceKm: (j['distanceKm'] as num?)?.toDouble(),
      routePoints: _parseRoute(j['routePoints']),
    );
  }

  List<LatLng> _parseRoute(dynamic raw) => (raw as List? ?? const [])
      .cast<List>()
      .map(
        (point) =>
            LatLng((point[1] as num).toDouble(), (point[0] as num).toDouble()),
      )
      .toList();

  Future<void> _postDriverLocation(Position fix) async {
    if (fix.isMocked ||
        fix.accuracy > 125 ||
        DateTime.now().difference(fix.timestamp) >
            const Duration(seconds: 30)) {
      throw StateError('A fresh, accurate device location is required.');
    }
    await _client.post(
      '/v1/ride/driver/location',
      auth: true,
      body: {
        'lat': fix.latitude,
        'lng': fix.longitude,
        'accuracy': fix.accuracy,
        'observedAt': fix.timestamp.toUtc().toIso8601String(),
      },
    );
  }

  Future<void> updateDriverProfile(Map<String, String> details) async {
    final raw = await _client.put(
      '/v1/ride/driver/profile',
      auth: true,
      body: details,
    ) as Map<String, dynamic>;
    _cacheOwnDriver(raw);
    _notify();
  }

  Future<List<Map<String, dynamic>>> getMessages(String tripId) async {
    final raw = await _client.get(
      '/v1/ride/trips/$tripId/messages',
      auth: true,
    ) as Map<String, dynamic>;
    return (raw['items'] as List).cast<Map<String, dynamic>>();
  }

  Future<void> sendMessage(String tripId, String message) async {
    await _client.post(
      '/v1/ride/trips/$tripId/messages',
      auth: true,
      body: {'message': message},
    );
  }

  Future<RideFareConfig> getFareConfig() async {
    final raw = await _client.get('/v1/ride/config') as Map<String, dynamic>;
    return _parseFareConfig(raw);
  }

  Future<RideFareConfig> updateFareConfig(RideFareConfig config) async {
    final raw = await _client.patch(
      '/v1/ride/ops/config',
      auth: true,
      body: {
        'baseEtb': config.baseEtb,
        'perKmEtb': config.perKmEtb,
        'minFareEtb': config.minFareEtb,
        'offerRadiusKm': config.offerRadiusKm,
        'etaBaseMin': config.etaBaseMin,
        'etaMinPerKm': config.etaMinPerKm,
      },
    ) as Map<String, dynamic>;
    return _parseFareConfig(raw);
  }

  Future<List<RideDriver>> getOpsDrivers() async {
    final raw = await _client.get(
      '/v1/ride/ops/drivers',
      auth: true,
      query: {'limit': '24'},
    );
    final items = ((raw as Map)['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseDriver)
        .toList();
    for (final d in items) {
      final idx = _drivers.indexWhere((x) => x.id == d.id);
      if (idx >= 0) {
        _drivers[idx] = d;
      } else {
        _drivers.add(d);
      }
    }
    final ids = items.map((driver) => driver.id).toSet();
    final old = List<RideDriver>.of(_opsDrivers);
    _opsDrivers
      ..clear()
      ..addAll(items)
      ..addAll(old.where((driver) => !ids.contains(driver.id)));
    if (!_opsDriversInitialized) {
      _opsDriversCursor = raw['next'] as String?;
      _opsDriversInitialized = true;
    }
    _notify();
    return List.unmodifiable(_opsDrivers);
  }

  bool get hasMoreOpsDrivers => _opsDriversCursor != null;
  Future<List<RideDriver>> loadMoreOpsDrivers() async {
    final cursor = _opsDriversCursor;
    if (cursor == null || _opsDriversLoading)
      return List.unmodifiable(_opsDrivers);
    _opsDriversLoading = true;
    try {
      final raw = await _client.get(
        '/v1/ride/ops/drivers',
        auth: true,
        query: {'limit': '24', 'cursor': cursor},
      );
      final items = ((raw as Map)['items'] as List)
          .cast<Map<String, dynamic>>()
          .map(_parseDriver)
          .toList();
      final ids = _opsDrivers.map((driver) => driver.id).toSet();
      _opsDrivers.addAll(items.where((driver) => !ids.contains(driver.id)));
      _opsDriversCursor = raw['next'] as String?;
      _opsDriversInitialized = true;
      _notify();
      return List.unmodifiable(_opsDrivers);
    } finally {
      _opsDriversLoading = false;
    }
  }

  Future<RideDriver> setDriverApproved({
    required String driverId,
    required bool approved,
    required String reference,
    DateTime? expiresAt,
    int? profileRevision,
  }) async {
    final raw = await _client.post(
      '/v1/ride/ops/drivers/$driverId/approve',
      auth: true,
      body: {
        'approved': approved,
        if (approved) ...{
          'caseReference': reference,
          'expiresAt': expiresAt!.toUtc().toIso8601String(),
          'profileRevision': profileRevision,
          'identityAndLicence': true,
          'vehicleAndInsurance': true,
          'backgroundAndTraining': true,
        } else
          'note': reference,
      },
    ) as Map<String, dynamic>;
    final driver = _parseDriver(raw);
    final idx = _drivers.indexWhere((d) => d.id == driver.id);
    if (idx >= 0) {
      _drivers[idx] = driver;
    } else {
      _drivers.add(driver);
    }
    _notify();
    return driver;
  }

  Future<List<RideTrip>> getOpsActiveTrips() async {
    final raw = await _client.get(
      '/v1/ride/ops/trips/active',
      auth: true,
      query: {'limit': '24'},
    );
    final items = ((raw as Map)['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseTrip)
        .toList();
    for (final t in items) {
      _upsertTrip(t, notify: false);
    }
    final ids = items.map((trip) => trip.id).toSet();
    final old = List<RideTrip>.of(_opsTrips);
    _opsTrips
      ..clear()
      ..addAll(items)
      ..addAll(old.where((trip) => !ids.contains(trip.id)));
    if (!_opsTripsInitialized) {
      _opsTripsCursor = raw['next'] as String?;
      _opsTripsInitialized = true;
    }
    _notify();
    return List.unmodifiable(_opsTrips);
  }

  bool get hasMoreOpsTrips => _opsTripsCursor != null;
  Future<List<RideTrip>> loadMoreOpsTrips() async {
    final cursor = _opsTripsCursor;
    if (cursor == null || _opsTripsLoading) return List.unmodifiable(_opsTrips);
    _opsTripsLoading = true;
    try {
      final raw = await _client.get(
        '/v1/ride/ops/trips/active',
        auth: true,
        query: {'limit': '24', 'cursor': cursor},
      );
      final items = ((raw as Map)['items'] as List)
          .cast<Map<String, dynamic>>()
          .map(_parseTrip)
          .toList();
      final ids = _opsTrips.map((trip) => trip.id).toSet();
      _opsTrips.addAll(items.where((trip) => !ids.contains(trip.id)));
      _opsTripsCursor = raw['next'] as String?;
      _opsTripsInitialized = true;
      _notify();
      return List.unmodifiable(_opsTrips);
    } finally {
      _opsTripsLoading = false;
    }
  }

  Future<RideTrip> opsCancelTrip(String tripId, {String? note}) async {
    final raw = await _client.post(
      '/v1/ride/ops/trips/$tripId/cancel',
      auth: true,
      body: {if (note != null && note.isNotEmpty) 'note': note},
    ) as Map<String, dynamic>;
    _opsTrips.removeWhere((trip) => trip.id == tripId);
    return _upsertTrip(_parseTrip(raw));
  }

  Future<void> opsReofferTrip(String tripId, String note) async {
    await _client.post(
      '/v1/ride/ops/trips/$tripId/reoffer',
      auth: true,
      body: {'note': note},
    );
  }

  Future<Map<String, dynamic>> getOpsTimeline(String tripId) async {
    return await _client.get('/v1/ride/ops/trips/$tripId/timeline', auth: true)
        as Map<String, dynamic>;
  }

  @override
  Future<RideMisconductReport> reportMisconduct({
    required String tripId,
    required String reason,
    String? note,
    bool urgent = false,
  }) async {
    final raw = await _client.post(
      '/v1/ride/trips/$tripId/report-misconduct',
      auth: true,
      body: {
        'reason': reason,
        'urgent': urgent,
        if (note != null && note.isNotEmpty) 'note': note,
      },
    ) as Map<String, dynamic>;
    final report = _parseMisconduct(raw);
    _opsReports.insert(0, report);
    return report;
  }

  Future<List<RideMisconductReport>> getOpsMisconductReports({
    String status = 'pending',
  }) async {
    final query = <String, String>{'status': status, 'limit': '24'};
    final raw = await _client.get(
      '/v1/ride/ops/misconduct-reports',
      auth: true,
      query: query,
    );
    final items = ((raw as Map)['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseMisconduct)
        .toList();
    if (status != 'pending') return items;
    final ids = items.map((report) => report.id).toSet();
    final old = List<RideMisconductReport>.of(_opsReports);
    _opsReports
      ..clear()
      ..addAll(items)
      ..addAll(old.where((report) => !ids.contains(report.id)));
    if (!_opsReportsInitialized) {
      _opsReportsCursor = raw['next'] as String?;
      _opsReportsInitialized = true;
    }
    return List.unmodifiable(_opsReports);
  }

  bool get hasMoreOpsReports => _opsReportsCursor != null;
  Future<List<RideMisconductReport>> loadMoreOpsReports() async {
    final cursor = _opsReportsCursor;
    if (cursor == null || _opsReportsLoading)
      return List.unmodifiable(_opsReports);
    _opsReportsLoading = true;
    try {
      final raw = await _client.get(
        '/v1/ride/ops/misconduct-reports',
        auth: true,
        query: {'status': 'pending', 'limit': '24', 'cursor': cursor},
      );
      final items = ((raw as Map)['items'] as List)
          .cast<Map<String, dynamic>>()
          .map(_parseMisconduct)
          .toList();
      final ids = _opsReports.map((report) => report.id).toSet();
      _opsReports.addAll(items.where((report) => !ids.contains(report.id)));
      _opsReportsCursor = raw['next'] as String?;
      _opsReportsInitialized = true;
      _notify();
      return List.unmodifiable(_opsReports);
    } finally {
      _opsReportsLoading = false;
    }
  }

  Future<RideMisconductReport> reviewMisconductReport(
    String id, {
    required String action,
    String? message,
    String? note,
  }) async {
    final raw = await _client.post(
      '/v1/ride/ops/misconduct-reports/$id/review',
      auth: true,
      body: {
        'action': action,
        if (message != null) 'message': message,
        if (note != null) 'note': note,
      },
    ) as Map<String, dynamic>;
    final report = _parseMisconduct(raw);
    _opsReports.removeWhere((item) => item.id == id);
    return report;
  }

  RideMisconductReport _parseMisconduct(Map<String, dynamic> j) {
    return RideMisconductReport(
      id: j['id'] as String,
      tripId: j['tripId'] as String,
      reporterUserId: j['reporterUserId'] as String,
      reporterRole: j['reporterRole'] as String? ?? '',
      accusedUserId: j['accusedUserId'] as String,
      reason: j['reason'] as String? ?? 'other',
      status: RideMisconductStatus.values.byName(j['status'] as String),
      note: j['note'] as String?,
      reviewNote: j['reviewNote'] as String?,
      priority: j['priority'] as String? ?? 'normal',
      createdAt: j['createdAt'] == null
          ? null
          : DateTime.tryParse(j['createdAt'].toString()),
    );
  }

  RideFareConfig _parseFareConfig(Map<String, dynamic> raw) {
    return RideFareConfig(
      baseEtb: (raw['baseEtb'] as num).toInt(),
      perKmEtb: (raw['perKmEtb'] as num).toDouble(),
      minFareEtb: (raw['minFareEtb'] as num).toInt(),
      offerRadiusKm: (raw['offerRadiusKm'] as num).toDouble(),
      etaBaseMin: (raw['etaBaseMin'] as num).toDouble(),
      etaMinPerKm: (raw['etaMinPerKm'] as num).toDouble(),
      vehicleClass: raw['vehicleClass'] as String? ?? 'Economy',
    );
  }
}
