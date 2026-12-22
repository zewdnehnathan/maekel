import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../components/ride_contact.dart';
import '../components/ride_map.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/ride_shell.dart';
import '../models/ride_models.dart';
import '../providers/ride_providers.dart';
import '../services/api_ride_repository.dart';
import '../../../core/locale/place_l10n.dart';
import '../../../l10n/app_localizations.dart';

class RideDriverScreen extends ConsumerStatefulWidget {
  const RideDriverScreen({super.key});

  @override
  ConsumerState<RideDriverScreen> createState() => _RideDriverScreenState();
}

class _RideDriverScreenState extends ConsumerState<RideDriverScreen> {
  DriverEarningsToday? _earnings;
  bool _loadingEarnings = false;
  Timer? _tick;
  ApiRideRepository? _api;
  List<RideTrip> _recent = const [];
  bool _changingAvailability = false;
  bool _changingTrip = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    final repo = ref.read(rideRepositoryProvider);
    if (repo is ApiRideRepository) _api = repo;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _api?.enableDriverMode();
      if (mounted) await _loadEarnings();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _api?.leaveDriverMode();
    super.dispose();
  }

  Future<void> _loadEarnings() async {
    final session = ref.read(rideDriverSessionProvider);
    if (session == null) return;
    setState(() => _loadingEarnings = true);
    try {
      final earnings = await ref
          .read(rideRepositoryProvider)
          .getDriverEarningsToday(session.driverId);
      final recent = await _api?.loadDriverHistory() ?? const <RideTrip>[];
      if (mounted)
        setState(() {
          _earnings = earnings;
          _recent = recent;
        });
    } catch (_) {
      // Keep prior earnings if refresh fails.
    } finally {
      if (mounted) setState(() => _loadingEarnings = false);
    }
  }

  Future<void> _report(RideTrip trip, String reason) async {
    try {
      await ref
          .read(rideRepositoryProvider)
          .reportTripProblem(tripId: trip.id, reason: reason);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!
                .rideReported(reason.replaceAll('_', ' ')),
          ),
        ),
      );
      await _loadEarnings();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _editProfile(RideDriver? driver) async {
    final api = _api;
    if (api == null) return;
    final l10n = AppLocalizations.of(context)!;
    final details = <String, String>{
      'name': driver?.name ?? '',
      'plate': driver?.plate ?? '',
      'carModel': driver?.carModel ?? '',
      'vehicleColor': driver?.vehicleColor ?? '',
    };
    final labels = {
      'name': l10n.rideDriverName,
      'plate': l10n.rideVehiclePlate,
      'carModel': l10n.rideVehicleModel,
      'vehicleColor': l10n.rideVehicleColor,
    };
    final form = GlobalKey<FormState>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l10n.rideDriverProfileTitle),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in labels.entries)
                TextFormField(
                  initialValue: details[entry.key],
                  decoration: InputDecoration(labelText: entry.value),
                  validator: (value) =>
                      (value ?? '').trim().length <
                          (entry.key == 'plate' ? 3 : 2)
                      ? entry.value
                      : null,
                  onChanged: (value) => details[entry.key] = value.trim(),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(dialog, true);
            },
            child: Text(l10n.save),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await api.updateDriverProfile(details);
    } catch (error) {
      _showError(error);
    }
  }

  void _showError(Object error) {
    if (mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$error')));
  }

  Future<void> _changeTrip(RideTrip trip, bool cash) async {
    if (_changingTrip) return;
    setState(() => _changingTrip = true);
    try {
      final repo = ref.read(rideRepositoryProvider);
      if (cash) {
        await repo.confirmCash(trip.id);
        if (mounted) await _loadEarnings();
      } else {
        await repo.driverAdvance(trip.id);
      }
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _changingTrip = false);
    }
  }

  String _offerCountdown(RideTrip trip) {
    final l10n = AppLocalizations.of(context)!;
    final expires = trip.offerExpiresAt;
    if (expires == null) return l10n.rideAcceptSoon;
    final secs = expires.difference(DateTime.now()).inSeconds;
    if (secs <= 0) return l10n.rideExpired;
    return l10n.rideSecsLeft(secs);
  }

  @override
  Widget build(BuildContext context) {
    final userId = ref.watch(rideUserIdProvider);
    final session = ref.watch(rideDriverSessionProvider);
    final active = ref.watch(rideDriverActiveTripProvider);
    final repo = ref.watch(rideRepositoryProvider);

    if (userId == null || session == null) {
      return RideShell(
        title: AppLocalizations.of(context)!.rideDriveTitle,
        child: Center(
          child: Text(AppLocalizations.of(context)!.signInRequired),
        ),
      );
    }

    final offers = repo.getOpenOffersForDriver(session.driverId);

    final l10n = AppLocalizations.of(context)!;

    return RideShell(
      title: l10n.rideDriveTitle,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          GlassPanel(
            accent: MaekelColors.ride,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.rideDriverMode,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  session.isApproved
                      ? l10n.rideGoOnlineHint
                      : l10n.ridePendingApproval,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(session.isOnline ? l10n.online : l10n.offline),
                  value: session.isOnline,
                  activeThumbColor: MaekelColors.ride,
                  onChanged:
                      session.isApproved &&
                          !_changingAvailability &&
                          (active == null || !session.isOnline)
                      ? (v) async {
                          setState(() => _changingAvailability = true);
                          try {
                            await ref
                                .read(rideRepositoryProvider)
                                .setDriverOnline(userId, v);
                            await _loadEarnings();
                          } catch (e) {
                            _showError(e);
                          } finally {
                            if (mounted)
                              setState(() => _changingAvailability = false);
                          }
                        }
                      : null,
                ),
                if (_api != null && active == null)
                  TextButton(
                    onPressed: () =>
                        _editProfile(repo.getDriver(session.driverId)),
                    child: Text(l10n.rideDriverProfileTitle),
                  ),
                if (!session.isApproved)
                  Text(
                    l10n.ridePendingApproval,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: MaekelColors.amber),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.rideTodaysEarnings.toUpperCase(),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          GlassPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.rideFareEtb(_earnings?.totalEtb ?? 0),
                  style: Theme.of(context).textTheme.headlineMedium
                      ?.copyWith(color: MaekelColors.signal),
                ),
                Text(
                  _loadingEarnings
                      ? l10n.rideRefreshing
                      : l10n.rideCompletedTripsToday(
                          _earnings?.trips.length ?? 0,
                        ),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (_earnings != null && _earnings!.trips.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  for (final trip in _earnings!.trips.take(5))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${localizedPlace(l10n, repo.getPlace(trip.pickupId)?.name ?? trip.pickupId)}'
                        ' → ${localizedPlace(l10n, repo.getPlace(trip.dropoffId)?.name ?? trip.dropoffId)}'
                        ' · ${trip.fareEtb} ETB',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_recent.isNotEmpty)
            ExpansionTile(
              title: Text(l10n.rideTripsTitle),
              children: [
                for (final trip in _recent)
                  ListTile(
                    title: Text(trip.status.localized(l10n)),
                    subtitle: Text(l10n.rideFareEtb(trip.fareEtb)),
                    trailing: IconButton(
                      onPressed: () =>
                          showRideSafetyReport(context, repo, trip.id),
                      tooltip: l10n.rideSafetyReport,
                      icon: const Icon(Icons.report_gmailerrorred_outlined),
                    ),
                  ),
                if (_api?.hasMoreDriverHistory == true)
                  TextButton(
                    onPressed: () async {
                      final trips = await _api!.loadMoreDriverHistory();
                      if (mounted) setState(() => _recent = trips);
                    },
                    child: const Text('Load older trips'),
                  ),
              ],
            ),
          if (active != null) ...[
            Text(
              l10n.rideActiveJob,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            GlassPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(active.status.localized(AppLocalizations.of(context)!)),
                  Text(
                    l10n.rideRouteArrow(
                      localizedPlace(
                        l10n,
                        repo.getPlace(active.pickupId)?.name ??
                            l10n.rideTripPickupPin,
                      ),
                      localizedPlace(
                        l10n,
                        repo.getPlace(active.dropoffId)?.name ??
                            l10n.rideTripDropoffPin,
                      ),
                    ),
                  ),
                  Text(
                    AppLocalizations.of(context)!
                        .rideFareDueCash(active.fareEtb),
                  ),
                  const SizedBox(height: 12),
                  RideMap(
                    pickupPoint: active.pickupPoint,
                    dropoffPoint: active.dropoffPoint,
                    routePoints: active.routePoints,
                    driverPoint: repo.getDriver(session.driverId)?.point,
                    height: 200,
                  ),
                  if (_api case final api?)
                    OutlinedButton.icon(
                      onPressed: () => showRideChat(context, api, active.id),
                      icon: const Icon(Icons.chat_outlined),
                      label: Text(l10n.rideSecureChat),
                    ),
                  if (active.status == TripStatus.inProgress)
                    FilledButton(
                      onPressed: _changingTrip
                          ? null
                          : () => _changeTrip(active, true),
                      child: Text(
                        AppLocalizations.of(context)!.rideCompleteCash,
                      ),
                    )
                  else if (active.status != TripStatus.completed)
                    FilledButton(
                      onPressed: _changingTrip
                          ? null
                          : () => _changeTrip(active, false),
                      child: Text(switch (active.status) {
                        TripStatus.assigned => AppLocalizations.of(
                          context,
                        )!.rideStartArriving,
                        TripStatus.arriving => AppLocalizations.of(
                          context,
                        )!.rideMarkArrived,
                        TripStatus.arrived => AppLocalizations.of(
                          context,
                        )!.rideStartTrip,
                        _ => AppLocalizations.of(context)!.rideAdvance,
                      }),
                    ),
                  const SizedBox(height: 10),
                  Text(
                    l10n.rideReportProblem.toUpperCase(),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (active.status != TripStatus.inProgress)
                        OutlinedButton(
                          onPressed: () => _report(active, 'no_show'),
                          child: Text(
                            AppLocalizations.of(context)!.ridePassengerNoShow,
                          ),
                        ),
                      OutlinedButton(
                        onPressed: () => _report(active, 'wrong_pin'),
                        child: Text(AppLocalizations.of(context)!.rideWrongPin),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            showRideSafetyReport(context, repo, active.id),
                        icon: const Icon(Icons.report_gmailerrorred_outlined),
                        label: Text(l10n.rideSafetyReport),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ] else ...[
            Text(
              AppLocalizations.of(context)!.rideOffers,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            if (!session.isOnline)
              Text(AppLocalizations.of(context)!.rideGoOnlineHint)
            else if (offers.isEmpty)
              Text(l10n.rideNoOffers)
            else
              ...offers.map((trip) {
                final pickup = repo.getPlace(trip.pickupId);
                final dropoff = repo.getPlace(trip.dropoffId);
                final countdown = _offerCountdown(trip);
                final expired = countdown == l10n.rideExpired;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: GlassPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${localizedPlace(l10n, pickup?.name ?? l10n.rideTripPickupPin)} → ${localizedPlace(l10n, dropoff?.name ?? l10n.rideTripDropoffPin)}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${trip.fareEtb} ETB · ${trip.status.localized(AppLocalizations.of(context)!)} · $countdown',
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: expired
                              ? null
                              : () async {
                                  try {
                                    await ref
                                        .read(rideRepositoryProvider)
                                        .acceptOffer(trip.id, session.driverId);
                                  } catch (e) {
                                    if (!mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('$e')),
                                    );
                                  }
                                },
                          child: Text(AppLocalizations.of(context)!.accept),
                        ),
                      ],
                    ),
                  ),
                );
              }),
          ],
        ],
      ),
    );
  }
}
