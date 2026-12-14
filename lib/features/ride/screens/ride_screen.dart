import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';

import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/location/device_location.dart';
import '../../../core/locale/place_l10n.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/ride_map.dart';
import '../components/ride_shell.dart';
import '../models/ride_models.dart';
import '../providers/ride_providers.dart';
import '../../../l10n/app_localizations.dart';

class RideScreen extends ConsumerStatefulWidget {
  const RideScreen({super.key});

  @override
  ConsumerState<RideScreen> createState() => _RideScreenState();
}

class _RideScreenState extends ConsumerState<RideScreen> {
  LatLng? _pickupPoint;
  LatLng? _dropoffPoint;
  String? _pickupId;
  String? _dropoffId;
  FareQuote? _quote;
  bool _quoting = false;
  bool _requesting = false;
  bool _pickingPickup = false;
  bool _locating = false;
  bool _usingGpsPickup = true;
  LatLng? _myLocation;
  String? _locationNote;
  bool _didAutoLocate = false;
  final _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrapLocation());
  }

  Future<void> _bootstrapLocation() async {
    final places = ref.read(ridePlacesProvider);
    if (places.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!mounted || _didAutoLocate) return;
      final again = ref.read(ridePlacesProvider);
      if (again.isEmpty) return;
      await _useMyLocation(again);
      return;
    }
    await _useMyLocation(places);
  }

  Future<void> _useMyLocation(List<RidePlace> places) async {
    if (_locating) return;
    setState(() {
      _locating = true;
      _locationNote = null;
    });
    try {
      final point = await getDeviceLatLng();
      if (!mounted) return;
      if (!isInRideServiceArea(point)) {
        // Emulator default GPS is Mountain View (37.42, -122.08). Never pin
        // that as pickup or the map jumps out of Addis.
        setState(() {
          _myLocation = null;
          _pickupPoint = null;
          _pickupId = null;
          _usingGpsPickup = false;
          _pickingPickup = true;
          _quote = null;
          _didAutoLocate = true;
          _locationNote = AppLocalizations.of(context)!.rideOutsideServiceArea;
        });
        return;
      }
      final nearest = nearestPlace(point, places);
      setState(() {
        _myLocation = point;
        _pickupPoint = point;
        _pickupId = nearest.id;
        _usingGpsPickup = true;
        _pickingPickup = false;
        _quote = null;
        _didAutoLocate = true;
        _locationNote = null;
      });
    } on DeviceLocationException catch (e) {
      if (!mounted) return;
      final noteL10n = AppLocalizations.of(context)!;
      setState(() {
        _usingGpsPickup = false;
        _pickingPickup = true;
        _locationNote = deviceLocationMessage(noteL10n, e);
        _didAutoLocate = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _usingGpsPickup = false;
        _pickingPickup = true;
        _locationNote = e.toString();
        _didAutoLocate = true;
      });
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _onMapTap(LatLng point, List<RidePlace> places) {
    setState(() {
      if (!isInRideServiceArea(point)) {
        _quote = null;
        _locationNote = AppLocalizations.of(context)!.rideOutsideNote;
        return;
      }

      if (_pickingPickup || _pickupPoint == null) {
        _pickupPoint = point;
        _pickupId = places.isEmpty ? null : nearestPlace(point, places).id;
        _usingGpsPickup = false;
        _pickingPickup = false;
        _locationNote = places.isEmpty
            ? AppLocalizations.of(context)!.rideMapPinWaiting
            : null;
        if (_dropoffId != null && _dropoffId == _pickupId) {
          _dropoffPoint = null;
          _dropoffId = null;
        }
      } else {
        _dropoffPoint = point;
        if (places.isEmpty) {
          _dropoffId = null;
          _locationNote = AppLocalizations.of(context)!.rideMapPinWaiting;
        } else {
          _dropoffId = nearestPlace(point, places).id;
          _locationNote = null;
          // Prefer a different hub ID when pin is far from pickup but same nearest.
          if (_dropoffId == _pickupId &&
              _pickupPoint != null &&
              const Distance().as(LengthUnit.Meter, _pickupPoint!, point) >
                  80) {
            final others = places.where((p) => p.id != _pickupId).toList();
            if (others.isNotEmpty) {
              _dropoffId = nearestPlace(point, others).id;
            }
          }
        }
      }
      _quote = null;
    });
  }

  String _fmt(LatLng p) =>
      '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';

  @override
  Widget build(BuildContext context) {
    final places = ref.watch(ridePlacesProvider);
    final active = ref.watch(rideActiveTripProvider);

    ref.listen(ridePlacesProvider, (prev, next) {
      if (!_didAutoLocate && next.isNotEmpty) {
        _useMyLocation(next);
      }
    });

    final l10n = AppLocalizations.of(context)!;

    return RideShell(
      title: l10n.rideTitle,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(
            l10n.rideGoAcross,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 6),
          Text(
            active != null
                ? l10n.rideMapActiveTrip
                : _pickingPickup
                ? l10n.rideMapPickPickup
                : l10n.rideMapPickDropoff,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: active != null
                  ? MaekelColors.muted
                  : _pickingPickup
                  ? MaekelColors.signal
                  : MaekelColors.amber,
            ),
          ),
          if (active != null) ...[
            const SizedBox(height: 14),
            InkWell(
              onTap: () => context.go('${AppRoutes.rideTrips}/${active.id}'),
              borderRadius: BorderRadius.circular(16),
              child: GlassPanel(
                accent: MaekelColors.amber,
                child: Row(
                  children: [
                    const Icon(
                      Icons.navigation_rounded,
                      color: MaekelColors.amber,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.rideActiveTripStatus(
                          active.status.localized(l10n),
                        ),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          RideMap(
            routePoints: _quote?.routePoints ?? const [],
            pickupPoint: _pickupPoint,
            dropoffPoint: _dropoffPoint,
            myLocation: _myLocation,
            onMapTap: active == null ? (p) => _onMapTap(p, places) : null,
            height: 280,
          ),
          const SizedBox(height: 10),
          if (_locating)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_locationNote != null) ...[
            Text(
              _locationNote!,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: MaekelColors.amber),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: Text(l10n.rideSetPickup),
                selected: _pickingPickup,
                onSelected: (_) => setState(() => _pickingPickup = true),
              ),
              ChoiceChip(
                label: Text(l10n.rideSetDropoff),
                selected: !_pickingPickup,
                onSelected: (_) => setState(() => _pickingPickup = false),
              ),
              ActionChip(
                avatar: const Icon(Icons.my_location_rounded, size: 16),
                label: Text(l10n.rideUseMyLocation),
                onPressed: places.isEmpty || active != null
                    ? null
                    : () => _useMyLocation(places),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchController,
            enabled: active == null,
            style: const TextStyle(color: MaekelColors.ink),
            decoration: InputDecoration(
              labelText: _pickingPickup
                  ? l10n.rideSetPickup
                  : l10n.rideSetDropoff,
              hintText: l10n.rideSearchHint,
              prefixIcon: const Icon(Icons.search_rounded),
            ),
            onChanged: (v) => setState(() => _searchQuery = v.trim()),
          ),
          if (_searchQuery.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...places
                .where((p) {
                  final q = _searchQuery.toLowerCase();
                  return p.name.toLowerCase().contains(q) ||
                      p.subcity.toLowerCase().contains(q);
                })
                .take(6)
                .map(
                  (p) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      tileColor: MaekelColors.panel,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      title: Text(localizedPlace(l10n, p.name)),
                      subtitle: Text(localizedPlace(l10n, p.subcity)),
                      onTap: () => _selectPlace(p),
                    ),
                  ),
                ),
          ],
          const SizedBox(height: 12),
          GlassPanel(
            accent: MaekelColors.ride,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CoordRow(
                  label: _usingGpsPickup
                      ? l10n.ridePickupYou.toUpperCase()
                      : l10n.ridePickup.toUpperCase(),
                  value: _pickupPoint == null
                      ? l10n.rideWaitingLocation
                      : _fmt(_pickupPoint!),
                  accent: MaekelColors.signal,
                ),
                const SizedBox(height: 14),
                _CoordRow(
                  label: l10n.foodDropoff,
                  value: _dropoffPoint == null
                      ? l10n.rideTapMapOnce
                      : _fmt(_dropoffPoint!),
                  accent: MaekelColors.amber,
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed:
                      _quoting ||
                          _pickupId == null ||
                          _dropoffId == null ||
                          active != null
                      ? null
                      : _getQuote,
                  child: _quoting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.rideGetQuote),
                ),
              ],
            ),
          ),
          if (_quote != null) ...[
            const SizedBox(height: 16),
            GlassPanel(
              accent: MaekelColors.amber,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    localizedVehicleClass(
                      l10n,
                      _quote!.vehicleClass,
                    ).toUpperCase(),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.rideFareEtb(_quote!.totalEtb),
                    style: Theme.of(context).textTheme.displayMedium
                        ?.copyWith(color: MaekelColors.signal, fontSize: 40),
                  ),
                  Text(
                    _quote!.distanceKm == null
                        ? l10n.rideDriverEta(_quote!.etaMinutes)
                        : '${l10n.rideStatusQuote} · ${_quote!.distanceKm!.toStringAsFixed(1)} km · ${l10n.rideDriverEta(_quote!.etaMinutes)}',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _requesting || active != null ? null : _request,
                    child: _requesting
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.4),
                          )
                        : Text(l10n.rideRequest),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _getQuote() async {
    if (_pickupId == null ||
        _dropoffId == null ||
        _pickupPoint == null ||
        _dropoffPoint == null) {
      return;
    }
    if (!isInRideServiceArea(_pickupPoint!) ||
        !isInRideServiceArea(_dropoffPoint!)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.rideOutsideServiceArea),
        ),
      );
      return;
    }
    setState(() => _quoting = true);
    try {
      final quote = await ref
          .read(rideRepositoryProvider)
          .getQuote(
            pickupId: _pickupId!,
            dropoffId: _dropoffId!,
            pickupLat: _pickupPoint!.latitude,
            pickupLng: _pickupPoint!.longitude,
            dropoffLat: _dropoffPoint!.latitude,
            dropoffLng: _dropoffPoint!.longitude,
          );
      if (mounted) setState(() => _quote = quote);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _quoting = false);
    }
  }

  void _selectPlace(RidePlace place) {
    setState(() {
      if (_pickingPickup || _pickupPoint == null) {
        _pickupPoint = place.point;
        _pickupId = place.id;
        _usingGpsPickup = false;
        _pickingPickup = false;
      } else {
        _dropoffPoint = place.point;
        _dropoffId = place.id;
      }
      _quote = null;
      _locationNote = null;
      _searchQuery = '';
      _searchController.clear();
    });
  }

  Future<void> _request() async {
    final userId = ref.read(rideUserIdProvider);
    final quote = _quote;
    if (userId == null || quote == null) return;
    if (quote.expiresAt?.isBefore(DateTime.now()) == true) {
      setState(() => _quote = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.rideQuoteExpired)),
      );
      return;
    }
    setState(() => _requesting = true);
    try {
      final trip = await ref
          .read(rideRepositoryProvider)
          .requestTrip(passengerId: userId, quote: quote);
      if (mounted) context.go('${AppRoutes.rideTrips}/${trip.id}');
    } catch (e) {
      if (mounted) {
        if (e is ApiException && e.code == 'quote_expired') {
          setState(() => _quote = null);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is ApiException && e.code == 'quote_expired'
                  ? AppLocalizations.of(context)!.rideQuoteExpired
                  : '$e',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }
}

class _CoordRow extends StatelessWidget {
  const _CoordRow({
    required this.label,
    required this.value,
    required this.accent,
  });

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: accent, fontSize: 11),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: 0.4,
          ),
        ),
      ],
    );
  }
}
