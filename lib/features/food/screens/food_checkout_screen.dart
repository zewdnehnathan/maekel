import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/location/device_location.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/food_shell.dart';
import '../components/food_location_picker.dart';
import '../models/food_models.dart';
import '../providers/food_providers.dart';
import '../../../core/locale/place_l10n.dart';
import '../../../l10n/app_localizations.dart';

class FoodCheckoutScreen extends ConsumerStatefulWidget {
  const FoodCheckoutScreen({super.key});

  @override
  ConsumerState<FoodCheckoutScreen> createState() => _FoodCheckoutScreenState();
}

class _FoodCheckoutScreenState extends ConsumerState<FoodCheckoutScreen> {
  static const _subcityOptions = [
    'Bole',
    'Kirkos',
    'Yeka',
    'CMC',
    'Kazanchis',
    'Arada',
  ];

  final _notes = TextEditingController();
  late final TextEditingController _label;
  late final TextEditingController _details;
  String _subcity = 'Bole';
  String? _selectedPlaceId;
  List<SavedPlace> _places = const [];
  List<DeliveryOrg> _deliveryOptions = const [];
  String? _selectedDeliveryOrgId;
  LatLng? _deliveryPoint;
  FoodDeliveryQuote? _deliveryQuote;
  String? _quoteError;
  bool _loadingQuote = false;
  int _quoteVersion = 0;
  bool _loadingDeliveryOptions = false;
  bool _submitting = false;
  bool _savingPlace = false;

  @override
  void initState() {
    super.initState();
    final l10n = AppLocalizations.of(context)!;
    _label = TextEditingController(text: l10n.foodHomeLabel);
    _details = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPlaces());
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadDeliveryOptions());
    final pin = ref.read(foodCoverageSubcityProvider);
    if (pin != null) _subcity = pin;
  }

  Future<void> _loadPlaces() async {
    try {
      final places = await ref.read(foodRepositoryProvider).refreshPlaces();
      if (!mounted) return;
      setState(() => _places = places);
    } catch (_) {}
  }

  Future<void> _loadDeliveryOptions() async {
    final merchantId = ref.read(foodCartProvider).merchantId;
    if (merchantId == null) return;
    setState(() => _loadingDeliveryOptions = true);
    try {
      final options = await ref
          .read(foodRepositoryProvider)
          .getDeliveryOptions(merchantId);
      if (!mounted) return;
      setState(() {
        _deliveryOptions = options;
        _selectedDeliveryOrgId = options.length == 1 ? options.single.id : null;
      });
      if (_deliveryPoint != null && _selectedDeliveryOrgId != null) {
        unawaited(_refreshDeliveryQuote());
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _loadingDeliveryOptions = false);
    }
  }

  @override
  void dispose() {
    _notes.dispose();
    _label.dispose();
    _details.dispose();
    super.dispose();
  }

  void _applyPlace(SavedPlace place) {
    setState(() {
      _selectedPlaceId = place.id;
      _label.text = place.label;
      _subcity = place.subcity;
      _details.text = place.details;
      _deliveryPoint = place.latitude == null || place.longitude == null
          ? null
          : LatLng(place.latitude!, place.longitude!);
      _deliveryQuote = null;
    });
    unawaited(_refreshDeliveryQuote());
  }

  Future<void> _chooseDeliveryPoint() async {
    var initialPoint = _deliveryPoint;
    try {
      initialPoint = await getDeviceLatLng();
    } catch (_) {
      // Keep a saved place's pin as the fallback when location is unavailable.
    }
    if (!mounted) return;
    final point = await showDialog<LatLng>(
      context: context,
      builder: (_) => FoodLocationPickerDialog(initialPoint: initialPoint),
    );
    if (!mounted || point == null) return;
    setState(() {
      _deliveryPoint = point;
      _deliveryQuote = null;
      _quoteError = null;
    });
    await _refreshDeliveryQuote();
  }

  Future<void> _selectDeliveryOrg(String? id) async {
    setState(() {
      _selectedDeliveryOrgId = id;
      _deliveryQuote = null;
      _quoteError = null;
    });
    await _refreshDeliveryQuote();
  }

  Future<void> _refreshDeliveryQuote() async {
    final version = ++_quoteVersion;
    final merchantId = ref.read(foodCartProvider).merchantId;
    final point = _deliveryPoint;
    final orgId = _selectedDeliveryOrgId;
    if (merchantId == null || point == null || orgId == null) {
      if (mounted) {
        setState(() {
          _deliveryQuote = null;
          _loadingQuote = false;
          _quoteError = null;
        });
      }
      return;
    }
    setState(() {
      _loadingQuote = true;
      _quoteError = null;
    });
    try {
      final quote = await ref
          .read(foodRepositoryProvider)
          .getDeliveryQuote(
            merchantId: merchantId,
            deliveryOrgId: orgId,
            deliveryLat: point.latitude,
            deliveryLng: point.longitude,
          );
      if (!mounted || version != _quoteVersion) return;
      setState(() => _deliveryQuote = quote);
    } catch (e) {
      if (!mounted || version != _quoteVersion) return;
      setState(() {
        _deliveryQuote = null;
        _quoteError = '$e';
      });
    } finally {
      if (mounted && version == _quoteVersion) {
        setState(() => _loadingQuote = false);
      }
    }
  }

  Future<void> _saveCurrentPlace() async {
    setState(() => _savingPlace = true);
    try {
      final saveL10n = AppLocalizations.of(context)!;
      final place = await ref
          .read(foodRepositoryProvider)
          .savePlace(
            label: _label.text.trim().isEmpty
                ? saveL10n.foodSavedLabel
                : _label.text.trim(),
            subcity: _subcity,
            details: _details.text.trim(),
            latitude: _deliveryPoint?.latitude,
            longitude: _deliveryPoint?.longitude,
          );
      if (!mounted) return;
      setState(() {
        _places = [place, ..._places.where((p) => p.id != place.id)];
        _selectedPlaceId = place.id;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.foodAddressSaved)),
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _savingPlace = false);
    }
  }

  Future<void> _place() async {
    final userId = ref.read(foodUserIdProvider);
    final cart = ref.read(foodCartProvider);
    final merchant = cart.merchantId == null
        ? null
        : ref.read(foodMerchantProvider(cart.merchantId!));
    if (userId == null || merchant == null) return;
    if (!merchant.selfDelivery && _selectedDeliveryOrgId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a delivery company.')),
      );
      return;
    }
    if (!merchant.selfDelivery && _deliveryPoint == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Set a delivery location on the map.')),
      );
      return;
    }
    if (!merchant.selfDelivery && _deliveryQuote == null) return;

    if (!merchant.covers(_subcity)) {
      final snackL10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            snackL10n.foodNoDeliverPin(localizedPlace(snackL10n, _subcity)),
          ),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      final order = await ref
          .read(foodRepositoryProvider)
          .placeOrder(
            customerId: userId,
            address: DeliveryAddress(
              label: _label.text.trim().isEmpty
                  ? AppLocalizations.of(context)!.foodHomeLabel
                  : _label.text.trim(),
              subcity: _subcity,
              details: _details.text.trim(),
              latitude: _deliveryPoint?.latitude,
              longitude: _deliveryPoint?.longitude,
            ),
            notes: _notes.text,
            deliveryOrgId: merchant.selfDelivery
                ? null
                : _selectedDeliveryOrgId,
          );
      if (!mounted) return;
      context.go('${AppRoutes.foodOrders}/${order.id}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(foodCartProvider);
    final merchant = cart.merchantId == null
        ? null
        : ref.watch(foodMerchantProvider(cart.merchantId!));
    final fee = merchant == null
        ? 0
        : merchant.selfDelivery
        ? merchant.deliveryFeeEtb
        : _deliveryQuote?.feeEtb ?? 0;

    final l10n = AppLocalizations.of(context)!;

    return FoodShell(
      title: l10n.foodCheckout,
      showBottomNav: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          GlassPanel(
            accent: MaekelColors.food,
            child: Text(
              l10n.foodCodBlurb,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.foodSavedPlaces.toUpperCase(),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          if (_places.isEmpty)
            Text(
              l10n.foodNoSavedPlaces,
              style: Theme.of(context).textTheme.bodySmall,
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in _places)
                  ChoiceChip(
                    label: Text(
                      '${p.label} · ${localizedPlace(l10n, p.subcity)}',
                    ),
                    selected: _selectedPlaceId == p.id,
                    onSelected: (_) => _applyPlace(p),
                    selectedColor: MaekelColors.food.withValues(alpha: 0.25),
                    labelStyle: TextStyle(
                      color: _selectedPlaceId == p.id
                          ? MaekelColors.food
                          : MaekelColors.ink,
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 14),
          TextField(
            controller: _label,
            style: const TextStyle(color: MaekelColors.ink),
            decoration: InputDecoration(labelText: l10n.foodLabel),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use
            value: _subcity,
            dropdownColor: MaekelColors.panel,
            decoration: InputDecoration(labelText: l10n.foodSubcity),
            items: [
              for (final s in _subcityOptions)
                DropdownMenuItem(
                  value: s,
                  child: Text(localizedPlace(l10n, s)),
                ),
            ],
            onChanged: (v) {
              if (v != null) {
                setState(() {
                  _subcity = v;
                  _selectedPlaceId = null;
                });
              }
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _details,
            style: const TextStyle(color: MaekelColors.ink),
            decoration: InputDecoration(labelText: l10n.foodAddressDetails),
          ),
          if (merchant != null && !merchant.selfDelivery) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _chooseDeliveryPoint,
                icon: const Icon(Icons.place_outlined),
                label: Text(
                  _deliveryPoint == null
                      ? 'Pin delivery location'
                      : 'Change delivery location',
                ),
              ),
            ),
            if (_deliveryPoint != null)
              Text(
                'Delivery pin: ${_deliveryPoint!.latitude.toStringAsFixed(5)}, ${_deliveryPoint!.longitude.toStringAsFixed(5)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _savingPlace ? null : _saveCurrentPlace,
              icon: const Icon(Icons.bookmark_add_outlined, size: 18),
              label: Text(
                _savingPlace ? l10n.foodSaving : l10n.foodSaveAddress,
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _notes,
            style: const TextStyle(color: MaekelColors.ink),
            decoration: InputDecoration(labelText: l10n.foodNotesRider),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.foodPaymentCod,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (merchant != null && !merchant.selfDelivery) ...[
            Text(
              'DELIVERY COMPANY · RATE PER KM',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            if (_loadingDeliveryOptions)
              const LinearProgressIndicator()
            else if (_deliveryOptions.isEmpty)
              const Text(
                'No delivery companies are available for this restaurant.',
              )
            else
              for (final option in _deliveryOptions)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  value: option.id,
                  groupValue: _selectedDeliveryOrgId,
                  onChanged: _selectDeliveryOrg,
                  title: Text(option.name),
                  subtitle: Text(
                    '${option.deliveryFeeEtb} ETB/km · ${option.riderCount} riders',
                  ),
                ),
          ],
          if (_loadingQuote) const LinearProgressIndicator(),
          if (_quoteError != null)
            Text(
              _quoteError!,
              style: const TextStyle(color: MaekelColors.danger),
            ),
          if (_deliveryQuote != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${_deliveryQuote!.distanceMethod == 'road' ? 'Road distance' : 'Straight-line estimate'}: ${_deliveryQuote!.distanceKm.toStringAsFixed(2)} km · ${_deliveryQuote!.rateEtbPerKm} ETB/km',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 8),
          Text(
            l10n.foodCheckoutSummary(
              cart.subtotalEtb,
              fee,
              cart.subtotalEtb + fee,
            ),
            style: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: MaekelColors.food),
          ),
          const SizedBox(height: 24),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: MaekelColors.food,
              foregroundColor: MaekelColors.ink,
            ),
            onPressed:
                _submitting ||
                    (merchant != null &&
                        !merchant.selfDelivery &&
                        (_loadingDeliveryOptions ||
                            _loadingQuote ||
                            _deliveryOptions.isEmpty ||
                            _selectedDeliveryOrgId == null ||
                            _deliveryPoint == null ||
                            _deliveryQuote == null))
                ? null
                : _place,
            child: _submitting
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  )
                : Text(l10n.foodPlaceOrderEtb(cart.subtotalEtb + fee)),
          ),
        ],
      ),
    );
  }
}
