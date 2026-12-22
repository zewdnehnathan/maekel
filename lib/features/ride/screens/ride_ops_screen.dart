import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/ride_shell.dart';
import '../components/ride_map.dart';
import '../models/ride_models.dart';
import '../services/api_ride_repository.dart';
import '../providers/ride_providers.dart';
import '../../../l10n/app_localizations.dart';

class RideOpsScreen extends ConsumerStatefulWidget {
  const RideOpsScreen({super.key});

  @override
  ConsumerState<RideOpsScreen> createState() => _RideOpsScreenState();
}

class _RideOpsScreenState extends ConsumerState<RideOpsScreen> {
  RideFareConfig? _config;
  List<RideDriver> _drivers = const [];
  List<RideTrip> _active = const [];
  List<RideMisconductReport> _reports = const [];
  bool _loading = true;
  String? _error;
  Timer? _safetyPoll;
  bool _checkingReports = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    _safetyPoll = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _refreshReports(),
    );
  }

  @override
  void dispose() {
    _safetyPoll?.cancel();
    super.dispose();
  }

  Future<void> _refreshReports() async {
    final repo = ref.read(rideRepositoryProvider);
    if (!mounted || repo is! ApiRideRepository || _checkingReports || _loading)
      return;
    _checkingReports = true;
    try {
      final reports = await repo.getOpsMisconductReports();
      if (mounted) setState(() => _reports = reports);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      _checkingReports = false;
    }
  }

  Future<void> _loadMore(String section) async {
    final repo = ref.read(rideRepositoryProvider);
    if (repo is! ApiRideRepository) return;
    try {
      if (section == 'drivers') {
        final items = await repo.loadMoreOpsDrivers();
        if (mounted) setState(() => _drivers = items);
      } else if (section == 'trips') {
        final items = await repo.loadMoreOpsTrips();
        if (mounted) setState(() => _active = items);
      } else {
        final items = await repo.loadMoreOpsReports();
        if (mounted) setState(() => _reports = items);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<String?> _reason() async {
    final l10n = AppLocalizations.of(context)!;
    var note = '';
    final form = GlobalKey<FormState>();
    return showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.rideOpsReason),
        content: Form(
          key: form,
          child: TextFormField(
            maxLength: 200,
            autofocus: true,
            validator: (value) =>
                (value ?? '').trim().length < 3 ? l10n.rideOpsReason : null,
            onChanged: (value) => note = value.trim(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(dialog, note);
            },
            child: Text(l10n.submit),
          ),
        ],
      ),
    );
  }

  Future<void> _showTimeline(String tripId, ApiRideRepository repo) async {
    try {
      final result = await repo.getOpsTimeline(tripId);
      if (!mounted) return;
      final fixes = (result['locationPoints'] as List)
          .cast<Map<String, dynamic>>();
      final events = (result['events'] as List).cast<Map<String, dynamic>>();
      final points = fixes.reversed
          .map(
            (fix) => LatLng(
              (fix['lat'] as num).toDouble(),
              (fix['lng'] as num).toDouble(),
            ),
          )
          .toList();
      final l10n = AppLocalizations.of(context)!;
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(l10n.details),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (points.isNotEmpty)
                SizedBox(
                  width: 420,
                  child: RideMap(
                    pickupPoint: points.first,
                    dropoffPoint: points.last,
                    routePoints: points,
                    height: 200,
                    interactive: false,
                  ),
                ),
              for (final event in events)
                ListTile(
                  title: Text('${event['action']}'),
                  subtitle: Text('${event['created_at']}'),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l10n.back),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _verifyDriver(RideDriver driver, ApiRideRepository repo) async {
    try {
      if (driver.isApproved) {
        final note = await _reason();
        if (note != null && mounted)
          await repo.setDriverApproved(
            driverId: driver.id,
            approved: false,
            reference: note,
          );
      } else {
        final l10n = AppLocalizations.of(context)!;
        var reference = '';
        var checks = false;
        DateTime? expires;
        final accepted = await showDialog<bool>(
          context: context,
          builder: (dialog) => StatefulBuilder(
            builder: (context, setLocal) => AlertDialog(
              scrollable: true,
              title: Text(l10n.rideApprove),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${driver.name} · ${driver.plate} · ${driver.carModel} · ${driver.vehicleColor ?? ''}',
                  ),
                  TextField(
                    maxLength: 100,
                    onChanged: (value) =>
                        setLocal(() => reference = value.trim()),
                    decoration: InputDecoration(
                      labelText: l10n.rideVerificationCase,
                    ),
                  ),
                  CheckboxListTile(
                    value: checks,
                    onChanged: (value) =>
                        setLocal(() => checks = value ?? false),
                    title: Text(l10n.rideVerificationChecks),
                  ),
                  TextButton(
                    onPressed: () async {
                      final now = DateTime.now();
                      final day = await showDatePicker(
                        context: context,
                        firstDate: now.add(const Duration(days: 1)),
                        lastDate: DateTime(now.year + 5),
                      );
                      if (day != null && context.mounted)
                        setLocal(() => expires = day);
                    },
                    child: Text(
                      expires == null
                          ? l10n.rideVerificationExpiry
                          : MaterialLocalizations.of(context)
                                .formatShortDate(expires!),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  onPressed: checks && reference.length >= 3 && expires != null
                      ? () => Navigator.pop(dialog, true)
                      : null,
                  child: Text(l10n.rideApprove),
                ),
              ],
            ),
          ),
        );
        if (accepted == true && mounted)
          await repo.setDriverApproved(
            driverId: driver.id,
            approved: true,
            reference: reference,
            expiresAt: expires,
            profileRevision: driver.profileRevision,
          );
      }
      if (mounted) await _load();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _load() async {
    final repo = ref.read(rideRepositoryProvider);
    if (repo is! ApiRideRepository) {
      setState(() {
        _loading = false;
        _error = AppLocalizations.of(context)!.rideOpsApiOnly;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final config = await repo.getFareConfig();
      final drivers = await repo.getOpsDrivers();
      final active = await repo.getOpsActiveTrips();
      final reports = await repo.getOpsMisconductReports();
      if (!mounted) return;
      setState(() {
        _config = config;
        _drivers = drivers;
        _active = active;
        _reports = reports;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _reviewReport(String id, String action) async {
    final repo = ref.read(rideRepositoryProvider);
    if (repo is! ApiRideRepository) return;
    final note = await _reason();
    if (note == null || !mounted) return;
    try {
      await repo.reviewMisconductReport(id, action: action, note: note);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Report $action')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _saveConfig() async {
    final config = _config;
    final repo = ref.read(rideRepositoryProvider);
    if (config == null || repo is! ApiRideRepository) return;
    try {
      final saved = await repo.updateFareConfig(config);
      if (!mounted) return;
      setState(() => _config = saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.rideFareConfigSaved),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final l10n = AppLocalizations.of(context)!;
    final repo = ref.watch(rideRepositoryProvider);

    return RideShell(
      title: l10n.rideOpsTitle,
      showBottomNav: false,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_error != null)
                  GlassPanel(accent: MaekelColors.danger, child: Text(_error!)),
                Text(
                  '${l10n.rideSafetyReport} (${_reports.length})',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                if (_reports.isEmpty)
                  GlassPanel(child: Text(l10n.rideNoSafetyReports)),
                for (final report in _reports) ...[
                  GlassPanel(
                    accent: MaekelColors.danger,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${report.reason} · trip ${report.tripId.substring(0, 8)}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (report.priority == 'urgent')
                          Text(
                            l10n.rideUrgentReport,
                            style: const TextStyle(color: MaekelColors.coral),
                          ),
                        Text(
                          '${report.reporterRole} → accused ${report.accusedUserId.substring(0, 8)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (report.note != null && report.note!.isNotEmpty)
                          Text(report.note!),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            if (repo is ApiRideRepository)
                              TextButton(
                                onPressed: () =>
                                    _showTimeline(report.tripId, repo),
                                child: Text(l10n.details),
                              ),
                            FilledButton(
                              onPressed: () => _reviewReport(report.id, 'warn'),
                              child: Text(l10n.rideWarn),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: MaekelColors.danger,
                              ),
                              onPressed: () =>
                                  _reviewReport(report.id, 'suspend'),
                              child: Text(l10n.rideSuspend),
                            ),
                            OutlinedButton(
                              onPressed: () =>
                                  _reviewReport(report.id, 'ignore'),
                              child: Text(l10n.rideDismissReport),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                if (repo is ApiRideRepository && repo.hasMoreOpsReports)
                  Center(
                    child: TextButton(
                      onPressed: () => _loadMore('reports'),
                      child: const Text('Load more reports'),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  AppLocalizations.of(context)!.rideFareConfig.toUpperCase(),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                if (config != null)
                  GlassPanel(
                    accent: MaekelColors.ride,
                    child: Column(
                      children: [
                        _numField(
                          l10n.rideBaseEtb,
                          config.baseEtb.toDouble(),
                          (v) => setState(
                            () => _config = RideFareConfig(
                              baseEtb: v.round(),
                              perKmEtb: config.perKmEtb,
                              minFareEtb: config.minFareEtb,
                              offerRadiusKm: config.offerRadiusKm,
                              etaBaseMin: config.etaBaseMin,
                              etaMinPerKm: config.etaMinPerKm,
                            ),
                          ),
                        ),
                        _numField(
                          l10n.ridePerKmEtb,
                          config.perKmEtb,
                          (v) => setState(
                            () => _config = RideFareConfig(
                              baseEtb: config.baseEtb,
                              perKmEtb: v,
                              minFareEtb: config.minFareEtb,
                              offerRadiusKm: config.offerRadiusKm,
                              etaBaseMin: config.etaBaseMin,
                              etaMinPerKm: config.etaMinPerKm,
                            ),
                          ),
                        ),
                        _numField(
                          l10n.rideMinFareEtb,
                          config.minFareEtb.toDouble(),
                          (v) => setState(
                            () => _config = RideFareConfig(
                              baseEtb: config.baseEtb,
                              perKmEtb: config.perKmEtb,
                              minFareEtb: v.round(),
                              offerRadiusKm: config.offerRadiusKm,
                              etaBaseMin: config.etaBaseMin,
                              etaMinPerKm: config.etaMinPerKm,
                            ),
                          ),
                        ),
                        _numField(
                          l10n.rideOfferRadiusKm,
                          config.offerRadiusKm,
                          (v) => setState(
                            () => _config = RideFareConfig(
                              baseEtb: config.baseEtb,
                              perKmEtb: config.perKmEtb,
                              minFareEtb: config.minFareEtb,
                              offerRadiusKm: v,
                              etaBaseMin: config.etaBaseMin,
                              etaMinPerKm: config.etaMinPerKm,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: _saveConfig,
                          child: Text(
                            AppLocalizations.of(context)!.rideSaveFareParams,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 18),
                Text(
                  AppLocalizations.of(context)!
                      .rideDrivers(_drivers.length)
                      .toUpperCase(),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                for (final d in _drivers) ...[
                  GlassPanel(
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                d.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                '${d.plate} · ${d.isOnline ? l10n.online : l10n.offline} · '
                                '${d.isApproved ? l10n.approved : l10n.pending}',
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () async {
                            final repo = ref.read(rideRepositoryProvider);
                            if (repo is! ApiRideRepository) return;
                            await _verifyDriver(d, repo);
                          },
                          child: Text(
                            d.isApproved ? l10n.rideSuspend : l10n.rideApprove,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (repo is ApiRideRepository && repo.hasMoreOpsDrivers)
                  Center(
                    child: TextButton(
                      onPressed: () => _loadMore('drivers'),
                      child: const Text('Load more drivers'),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  AppLocalizations.of(context)!
                      .rideActiveTrips(_active.length)
                      .toUpperCase(),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                if (_active.isEmpty)
                  Text(AppLocalizations.of(context)!.rideNoActiveTrips)
                else
                  for (final trip in _active) ...[
                    GlassPanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${trip.status.localized(AppLocalizations.of(context)!)} · ${trip.fareEtb} ETB',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text('${trip.pickupId} → ${trip.dropoffId}'),
                          TextButton(
                            onPressed: () async {
                              final repo = ref.read(rideRepositoryProvider);
                              if (repo is! ApiRideRepository) return;
                              final note = await _reason();
                              if (note == null || !mounted) return;
                              try {
                                await repo.opsCancelTrip(trip.id, note: note);
                                if (mounted) await _load();
                              } catch (error) {
                                if (mounted)
                                  ScaffoldMessenger.of(this.context)
                                      .showSnackBar(
                                        SnackBar(content: Text('$error')),
                                      );
                              }
                            },
                            child: Text(
                              AppLocalizations.of(context)!.rideForceCancel,
                            ),
                          ),
                          if (repo is ApiRideRepository &&
                              [
                                TripStatus.assigned,
                                TripStatus.arriving,
                                TripStatus.arrived,
                              ].contains(trip.status))
                            TextButton(
                              onPressed: () async {
                                final note = await _reason();
                                if (!mounted || note == null) return;
                                try {
                                  await repo.opsReofferTrip(trip.id, note);
                                  if (mounted) await _load();
                                } catch (error) {
                                  if (mounted)
                                    ScaffoldMessenger.of(this.context)
                                        .showSnackBar(
                                          SnackBar(content: Text('$error')),
                                        );
                                }
                              },
                              child: Text(l10n.rideReofferTrip),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                if (repo is ApiRideRepository && repo.hasMoreOpsTrips)
                  Center(
                    child: TextButton(
                      onPressed: () => _loadMore('trips'),
                      child: const Text('Load more trips'),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _numField(String label, double value, ValueChanged<double> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextFormField(
        initialValue: value.toString(),
        style: const TextStyle(color: MaekelColors.ink),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label),
        onChanged: (raw) {
          final v = double.tryParse(raw);
          if (v != null) onChanged(v);
        },
      ),
    );
  }
}
