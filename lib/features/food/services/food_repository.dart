import 'dart:async';
import 'dart:math';

import '../models/food_models.dart';

abstract class FoodRepository {
  List<FoodMerchant> getMerchants({
    MerchantKind? kind,
    String query = '',
    String? subcity,
  });
  FoodMerchant? getMerchant(String id);
  List<MenuItem> getMenu(String merchantId);
  FoodCart getCart();
  Future<void> addToCart({
    required MenuItem item,
    required int quantity,
    List<String> modifierIds,
  });
  Future<void> updateQty(String itemId, int quantity);
  Future<void> clearCart();
  List<FoodOrder> getOrdersForCustomer(String customerId);
  FoodOrder? getOrder(String id);
  Future<FoodOrder> placeOrder({
    required String customerId,
    required DeliveryAddress address,
    required String notes,
    String? deliveryOrgId,
  });
  Future<FoodOrder> cancelOrder(String orderId);
  Future<FoodOrder> completeWithOtp({
    required String orderId,
    required String otp,
  });

  /// Ops-only force advance (legacy demo).
  Future<FoodOrder> advanceOrder(String orderId);

  List<SavedPlace> getPlaces();
  Future<List<SavedPlace>> refreshPlaces();
  Future<SavedPlace> savePlace({
    required String label,
    required String subcity,
    required String details,
    double? latitude,
    double? longitude,
  });
  Future<void> deletePlace(String id);
  Future<FoodDeliveryQuote> getDeliveryQuote({
    required String merchantId,
    required String deliveryOrgId,
    required double deliveryLat,
    required double deliveryLng,
  });

  Future<FoodMerchant?> getMyMerchant();
  Future<List<FoodMerchant>> getClaimableMerchants();
  Future<FoodMerchant> claimMerchant(String merchantId);
  Future<FoodMerchant> setMerchantOpen(bool isOpen);
  Future<FoodMerchant> setMerchantPickupLocation({
    required double latitude,
    required double longitude,
  });
  Future<List<FoodOrder>> getMerchantOrders();
  Future<List<FoodActivityReportRow>> getMerchantActivityReport({
    required DateTime from,
    required DateTime to,
  });
  Future<List<MenuItem>> getMerchantMenu();
  Future<String> uploadDishPhoto({
    required List<int> bytes,
    required String filename,
    String contentType,
  });
  Future<MenuItem> createMenuItem({
    required String name,
    required int priceEtb,
    String description = '',
    String? photoUrl,
    bool available = true,
    List<MenuModifier> modifiers = const [],
  });
  Future<MenuItem> updateMenuItem(
    String itemId, {
    String? name,
    int? priceEtb,
    String? description,
    String? photoUrl,
    bool? available,
    List<MenuModifier>? modifiers,
  });
  Future<void> deleteMenuItem(String itemId);
  Future<FoodOrder> merchantAccept(String orderId);
  Future<FoodOrder> merchantReject(String orderId, {String reason});
  Future<FoodOrder> merchantPreparing(String orderId);
  Future<FoodOrder> merchantReady(String orderId);

  Future<RiderJobs> getRiderJobs();
  Future<FoodOrder> riderClaim(String orderId);
  Future<FoodOrder> riderPickup(String orderId);
  Future<FoodOrder> riderOnTheWay(String orderId);
  Future<FoodOrder> riderComplete(String orderId, {required String otp});

  Future<FoodOpsBoard> getOpsBoard();
  Future<void> opsOnboardDeliveryOrg({
    required String name,
    required String ownerPhone,
  });
  Future<FoodMerchant> opsOnboardMerchant({
    required String name,
    required MerchantKind kind,
    required String subcity,
    List<String> coverageSubcities,
    int deliveryFeeEtb,
    int minOrderEtb,
    String? ownerPhone,
  });
  Future<FoodMerchant> opsAssignOwner(
    String merchantId, {
    String? ownerPhone,
    String? ownerUserId,
  });
  Future<FoodOrder> opsReassign(String orderId, {String? riderId});
  Future<FoodOrder> opsCancel(String orderId, {String reason});

  Future<String> uploadApplicationMedia({
    required List<int> bytes,
    required String filename,
    String contentType,
  });
  Future<FoodApplication> submitApplication({
    required FoodApplicationKind kind,
    required String title,
    required String subcity,
    String? licenseMediaId,
  });
  Future<FoodApplication> resubmitApplication({
    required String applicationId,
    required FoodApplicationKind kind,
    required String title,
    required String subcity,
    String? licenseMediaId,
  });
  Future<List<FoodApplication>> myApplications();
  Future<List<FoodApplication>> opsListApplications({String status});
  Future<void> opsApproveApplication(String id, {String? note});
  Future<void> opsReturnApplication(String id, {required String note});
  Future<void> opsRejectApplication(String id);

  Future<FoodMerchant> setSelfDelivery(bool enabled);
  Future<List<DeliveryOrg>> getDeliveryPartners();
  Future<List<DeliveryOrg>> getDeliveryOptions(String merchantId);
  Future<DeliveryOrg> setDeliveryFee(int deliveryFeeEtb);
  Future<FoodMerchant> setMerchantDeliveryPartners(List<String> deliveryOrgIds);
  Future<List<DeliveryMember>> getMerchantRiders();
  Future<DeliveryMember> addMerchantRider(String phone);
  Future<void> removeMerchantRider(String riderUserId);

  Future<DeliveryOrg> getDeliveryOrg();
  Future<List<DeliveryMember>> getDeliveryMembers();
  Future<DeliveryMember> addDeliveryMember(String phone);
  Future<void> removeDeliveryMember(String riderUserId);
  Future<List<FoodOrder>> getDeliveryActiveOrders();
  Future<List<FoodActivityReportRow>> getDeliveryActivityReport({
    required DateTime from,
    required DateTime to,
  });
  Future<List<FoodOrder>> getDeliveryReportableOrders();
  Future<CustomerReport> reportCustomer({
    required String orderId,
    String reason,
    String? note,
  });
  Future<List<CustomerReport>> opsListReports({String status});
  Future<CustomerReport> opsReviewReport(
    String id, {
    required String action,
    String? message,
    String? note,
  });

  Stream<void> get changes;
}

class InMemoryFoodRepository implements FoodRepository {
  InMemoryFoodRepository();

  final _controller = StreamController<void>.broadcast();
  final _merchants = <FoodMerchant>[];
  final _menu = <MenuItem>[];
  final _orders = <FoodOrder>[];
  FoodCart _cart = const FoodCart();
  int _seq = 200;
  final _rng = Random();

  void _notify() => _controller.add(null);

  String _id(String prefix) {
    _seq += 1;
    return '$prefix-$_seq';
  }

  @override
  Stream<void> get changes => _controller.stream;

  @override
  List<FoodMerchant> getMerchants({
    MerchantKind? kind,
    String query = '',
    String? subcity,
  }) {
    Iterable<FoodMerchant> list = _merchants;
    if (kind != null) {
      list = list.where((m) => m.kind == kind);
    }
    if (subcity != null)
      list = list.where((merchant) => merchant.covers(subcity));
    final q = query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((m) {
        if (m.name.toLowerCase().contains(q) ||
            m.subcity.toLowerCase().contains(q)) {
          return true;
        }
        return _menu.any(
          (i) =>
              i.merchantId == m.id &&
              (i.name.toLowerCase().contains(q) ||
                  i.description.toLowerCase().contains(q)),
        );
      });
    }
    return list.toList();
  }

  @override
  FoodMerchant? getMerchant(String id) {
    for (final m in _merchants) {
      if (m.id == id) return m;
    }
    return null;
  }

  @override
  List<MenuItem> getMenu(String merchantId) {
    return _menu.where((i) => i.merchantId == merchantId).toList();
  }

  @override
  FoodCart getCart() => _cart;

  @override
  Future<void> addToCart({
    required MenuItem item,
    required int quantity,
    List<String> modifierIds = const [],
  }) async {
    if (!item.available) {
      throw StateError('This item is unavailable right now.');
    }
    if (_cart.merchantId != null && _cart.merchantId != item.merchantId) {
      throw StateError('Cart holds another restaurant. Clear cart first.');
    }
    final lines = [..._cart.lines];
    final idx = lines.indexWhere(
      (l) =>
          l.item.id == item.id && _sameMods(l.selectedModifierIds, modifierIds),
    );
    if (idx >= 0) {
      lines[idx] = lines[idx].copyWith(
        quantity: lines[idx].quantity + quantity,
      );
    } else {
      lines.add(
        CartLine(
          item: item,
          quantity: quantity,
          selectedModifierIds: modifierIds,
        ),
      );
    }
    _cart = FoodCart(merchantId: item.merchantId, lines: lines);
    _notify();
  }

  bool _sameMods(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final sa = [...a]..sort();
    final sb = [...b]..sort();
    for (var i = 0; i < sa.length; i++) {
      if (sa[i] != sb[i]) return false;
    }
    return true;
  }

  @override
  Future<void> updateQty(String itemId, int quantity) async {
    if (quantity <= 0) {
      final lines = _cart.lines.where((l) => l.item.id != itemId).toList();
      _cart = lines.isEmpty
          ? const FoodCart()
          : FoodCart(merchantId: _cart.merchantId, lines: lines);
    } else {
      final lines = _cart.lines
          .map((l) => l.item.id == itemId ? l.copyWith(quantity: quantity) : l)
          .toList();
      _cart = FoodCart(merchantId: _cart.merchantId, lines: lines);
    }
    _notify();
  }

  @override
  Future<void> clearCart() async {
    _cart = const FoodCart();
    _notify();
  }

  @override
  List<FoodOrder> getOrdersForCustomer(String customerId) {
    final list = _orders.where((o) => o.customerId == customerId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  FoodOrder? getOrder(String id) {
    for (final o in _orders) {
      if (o.id == id) return o;
    }
    return null;
  }

  @override
  Future<FoodOrder> placeOrder({
    required String customerId,
    required DeliveryAddress address,
    required String notes,
    String? deliveryOrgId,
  }) async {
    if (_cart.isEmpty || _cart.merchantId == null) {
      throw StateError('Cart is empty');
    }
    final merchant = getMerchant(_cart.merchantId!);
    if (merchant == null || !merchant.isOpen) {
      throw StateError('Merchant unavailable');
    }
    if (_cart.subtotalEtb < merchant.minOrderEtb) {
      throw StateError('Minimum order is ${merchant.minOrderEtb} ETB');
    }

    await Future<void>.delayed(const Duration(milliseconds: 400));
    final otp = (_rng.nextInt(900000) + 100000).toString();
    final order = FoodOrder(
      id: _id('ord'),
      customerId: customerId,
      merchantId: merchant.id,
      lines: List.unmodifiable(_cart.lines),
      address: address,
      notes: notes.trim(),
      subtotalEtb: _cart.subtotalEtb,
      deliveryFeeEtb: merchant.deliveryFeeEtb,
      deliveryOrgId: deliveryOrgId,
      paymentMethod: PaymentMethod.cashOnDelivery,
      status: OrderStatus.placed,
      deliveryOtp: otp,
      createdAt: DateTime.now(),
    );
    _orders.insert(0, order);
    _cart = const FoodCart();
    _notify();

    // Manual merchant/rider flow — no auto-advance in local repo either.
    return order;
  }

  @override
  Future<FoodOrder> cancelOrder(String orderId) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Order not found');
    final order = _orders[idx];
    if (!order.canCancel) {
      throw StateError('Cannot cancel after preparing starts');
    }
    _orders[idx] = order.copyWith(
      status: OrderStatus.cancelled,
      cancelledAt: DateTime.now(),
    );
    _notify();
    return _orders[idx];
  }

  @override
  Future<FoodOrder> completeWithOtp({
    required String orderId,
    required String otp,
  }) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Order not found');
    final order = _orders[idx];
    if (order.status != OrderStatus.onTheWay &&
        order.status != OrderStatus.pickedUp) {
      throw StateError('Order is not out for delivery yet');
    }
    if (otp.trim() != order.deliveryOtp) {
      throw StateError('Wrong delivery OTP');
    }
    _orders[idx] = order.copyWith(status: OrderStatus.delivered);
    _notify();
    return _orders[idx];
  }

  @override
  Future<FoodOrder> advanceOrder(String orderId) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Order not found');
    final order = _orders[idx];
    final next = switch (order.status) {
      OrderStatus.placed => OrderStatus.confirmed,
      OrderStatus.confirmed => OrderStatus.preparing,
      OrderStatus.preparing => OrderStatus.ready,
      OrderStatus.ready => OrderStatus.pickedUp,
      OrderStatus.pickedUp => OrderStatus.onTheWay,
      OrderStatus.onTheWay => OrderStatus.delivered,
      OrderStatus.delivered => order.status,
      OrderStatus.cancelled => order.status,
    };
    _orders[idx] = order.copyWith(status: next);
    _notify();
    return _orders[idx];
  }

  final _places = <SavedPlace>[];
  String? _ownerMerchantId;

  FoodActivityReportRow _reportRow(FoodOrder order) => FoodActivityReportRow(
    orderId: order.id,
    createdAt: order.createdAt,
    status: order.status,
    subtotalEtb: order.subtotalEtb,
    deliveryFeeEtb: order.deliveryFeeEtb,
    merchantName: getMerchant(order.merchantId)?.name ?? 'Restaurant',
    deliveryDistanceKm: order.deliveryDistanceKm,
  );

  @override
  List<SavedPlace> getPlaces() => List.unmodifiable(_places);

  @override
  Future<List<SavedPlace>> refreshPlaces() async => getPlaces();

  @override
  Future<SavedPlace> savePlace({
    required String label,
    required String subcity,
    required String details,
    double? latitude,
    double? longitude,
  }) async {
    final place = SavedPlace(
      id: _id('plc'),
      label: label,
      subcity: subcity,
      details: details,
      latitude: latitude,
      longitude: longitude,
    );
    _places.insert(0, place);
    _notify();
    return place;
  }

  @override
  Future<void> deletePlace(String id) async {
    _places.removeWhere((p) => p.id == id);
    _notify();
  }

  @override
  Future<FoodDeliveryQuote> getDeliveryQuote({
    required String merchantId,
    required String deliveryOrgId,
    required double deliveryLat,
    required double deliveryLng,
  }) async {
    final merchant = getMerchant(merchantId);
    if (merchant?.pickupLat == null || merchant?.pickupLng == null) {
      throw StateError('Restaurant pickup pin has not been set');
    }
    final meters = _distanceMeters(
      merchant!.pickupLat!,
      merchant.pickupLng!,
      deliveryLat,
      deliveryLng,
    );
    const rate = 70;
    return FoodDeliveryQuote(
      distanceKm: meters / 1000,
      rateEtbPerKm: rate,
      feeEtb: (rate * meters / 1000).ceil(),
    );
  }

  double _distanceMeters(double lat1, double lng1, double lat2, double lng2) {
    const radius = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180;
    final dLng = (lng2 - lng1) * pi / 180;
    final a =
        pow(sin(dLat / 2), 2) +
        cos(lat1 * pi / 180) * cos(lat2 * pi / 180) * pow(sin(dLng / 2), 2);
    return radius * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  @override
  Future<FoodMerchant?> getMyMerchant() async {
    if (_ownerMerchantId == null) return null;
    return getMerchant(_ownerMerchantId!);
  }

  @override
  Future<List<FoodMerchant>> getClaimableMerchants() async {
    return _merchants.where((m) => m.ownerUserId == null).toList();
  }

  @override
  Future<FoodMerchant> claimMerchant(String merchantId) async {
    final idx = _merchants.indexWhere((m) => m.id == merchantId);
    if (idx < 0) throw StateError('Not found');
    _ownerMerchantId = merchantId;
    _merchants[idx] = _merchants[idx].copyWith(ownerUserId: 'local');
    _notify();
    return _merchants[idx];
  }

  @override
  Future<FoodMerchant> setMerchantOpen(bool isOpen) async {
    final id = _ownerMerchantId;
    if (id == null) throw StateError('No merchant');
    final idx = _merchants.indexWhere((m) => m.id == id);
    _merchants[idx] = _merchants[idx].copyWith(isOpen: isOpen);
    _notify();
    return _merchants[idx];
  }

  @override
  Future<FoodMerchant> setMerchantPickupLocation({
    required double latitude,
    required double longitude,
  }) async {
    if (_merchants.isEmpty) throw StateError('No merchant');
    _merchants[0] = _merchants[0].copyWith(
      pickupLat: latitude,
      pickupLng: longitude,
    );
    _notify();
    return _merchants[0];
  }

  @override
  Future<List<FoodOrder>> getMerchantOrders() async {
    final id = _ownerMerchantId;
    if (id == null) return const [];
    return _orders
        .where(
          (o) =>
              o.merchantId == id &&
              o.status != OrderStatus.delivered &&
              o.status != OrderStatus.cancelled,
        )
        .toList();
  }

  @override
  Future<List<FoodActivityReportRow>> getMerchantActivityReport({
    required DateTime from,
    required DateTime to,
  }) async {
    final merchantId = _ownerMerchantId;
    if (merchantId == null) return const [];
    return _orders
        .where(
          (order) =>
              order.merchantId == merchantId &&
              !order.createdAt.isBefore(from) &&
              order.createdAt.isBefore(to.add(const Duration(days: 1))),
        )
        .map((order) => _reportRow(order))
        .toList();
  }

  @override
  Future<List<MenuItem>> getMerchantMenu() async {
    final id = _ownerMerchantId;
    if (id == null) return const [];
    return getMenu(id);
  }

  @override
  Future<String> uploadDishPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  }) async {
    return 'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?w=700';
  }

  @override
  Future<MenuItem> createMenuItem({
    required String name,
    required int priceEtb,
    String description = '',
    String? photoUrl,
    bool available = true,
    List<MenuModifier> modifiers = const [],
  }) async {
    final id = _ownerMerchantId;
    if (id == null) throw StateError('No merchant');
    final item = MenuItem(
      id: _id('i'),
      merchantId: id,
      name: name,
      description: description,
      priceEtb: priceEtb,
      photoUrl:
          photoUrl ??
          'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?w=700',
      available: available,
      modifiers: [
        for (var i = 0; i < modifiers.length; i++)
          MenuModifier(
            id: modifiers[i].id.isEmpty ? _id('mod') : modifiers[i].id,
            name: modifiers[i].name,
            priceEtb: modifiers[i].priceEtb,
          ),
      ],
    );
    _menu.add(item);
    _notify();
    return item;
  }

  @override
  Future<MenuItem> updateMenuItem(
    String itemId, {
    String? name,
    int? priceEtb,
    String? description,
    String? photoUrl,
    bool? available,
    List<MenuModifier>? modifiers,
  }) async {
    final idx = _menu.indexWhere((i) => i.id == itemId);
    if (idx < 0) throw StateError('Not found');
    final cur = _menu[idx];
    final next = MenuItem(
      id: cur.id,
      merchantId: cur.merchantId,
      name: name ?? cur.name,
      description: description ?? cur.description,
      priceEtb: priceEtb ?? cur.priceEtb,
      photoUrl: photoUrl ?? cur.photoUrl,
      available: available ?? cur.available,
      modifiers: modifiers ?? cur.modifiers,
    );
    _menu[idx] = next;
    _notify();
    return next;
  }

  @override
  Future<void> deleteMenuItem(String itemId) async {
    _menu.removeWhere((i) => i.id == itemId);
    _notify();
  }

  @override
  Future<FoodOrder> merchantAccept(String orderId) => advanceOrder(orderId);

  @override
  Future<FoodOrder> merchantReject(
    String orderId, {
    String reason = 'Rejected by merchant',
  }) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Order not found');
    _orders[idx] = _orders[idx].copyWith(
      status: OrderStatus.cancelled,
      cancelledAt: DateTime.now(),
      rejectReason: reason,
    );
    _notify();
    return _orders[idx];
  }

  @override
  Future<FoodOrder> merchantPreparing(String orderId) => advanceOrder(orderId);

  @override
  Future<FoodOrder> merchantReady(String orderId) => advanceOrder(orderId);

  @override
  Future<RiderJobs> getRiderJobs() async {
    final available = _orders
        .where((o) => o.status == OrderStatus.ready && o.riderId == null)
        .toList();
    final active = _orders
        .where(
          (o) =>
              o.riderId == 'local' &&
              (o.status == OrderStatus.ready ||
                  o.status == OrderStatus.pickedUp ||
                  o.status == OrderStatus.onTheWay),
        )
        .toList();
    return RiderJobs(available: available, active: active);
  }

  @override
  Future<FoodOrder> riderClaim(String orderId) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Not found');
    _orders[idx] = _orders[idx].copyWith(riderId: 'local');
    _notify();
    return _orders[idx];
  }

  @override
  Future<FoodOrder> riderPickup(String orderId) => advanceOrder(orderId);

  @override
  Future<FoodOrder> riderOnTheWay(String orderId) => advanceOrder(orderId);

  @override
  Future<FoodOrder> riderComplete(String orderId, {required String otp}) =>
      completeWithOtp(orderId: orderId, otp: otp);

  @override
  Future<FoodOpsBoard> getOpsBoard() async {
    return FoodOpsBoard(
      orders: List.unmodifiable(_orders),
      merchants: _merchants,
    );
  }

  @override
  Future<void> opsOnboardDeliveryOrg({
    required String name,
    required String ownerPhone,
  }) async {
    throw UnsupportedError('Delivery company onboarding requires the API');
  }

  @override
  Future<FoodMerchant> opsOnboardMerchant({
    required String name,
    required MerchantKind kind,
    required String subcity,
    List<String> coverageSubcities = const [],
    int deliveryFeeEtb = 70,
    int minOrderEtb = 150,
    String? ownerPhone,
  }) async {
    final m = FoodMerchant(
      id: _id('m'),
      name: name,
      kind: kind,
      subcity: subcity,
      isOpen: true,
      etaMinutes: 35,
      deliveryFeeEtb: deliveryFeeEtb,
      minOrderEtb: minOrderEtb,
      rating: 4.0,
      coverUrl:
          'https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?w=900',
      hoursLabel: '10:00 – 22:00',
      ownerUserId: ownerPhone != null ? 'local-owner' : null,
      coverageSubcities: coverageSubcities.isEmpty
          ? [subcity]
          : coverageSubcities,
    );
    _merchants.add(m);
    _notify();
    return m;
  }

  @override
  Future<FoodMerchant> opsAssignOwner(
    String merchantId, {
    String? ownerPhone,
    String? ownerUserId,
  }) async {
    final idx = _merchants.indexWhere((m) => m.id == merchantId);
    if (idx < 0) throw StateError('Not found');
    _merchants[idx] = _merchants[idx].copyWith(
      ownerUserId: ownerUserId ?? (ownerPhone != null ? 'local-owner' : null),
    );
    _notify();
    return _merchants[idx];
  }

  @override
  Future<FoodOrder> opsReassign(String orderId, {String? riderId}) async {
    final idx = _orders.indexWhere((o) => o.id == orderId);
    if (idx < 0) throw StateError('Not found');
    _orders[idx] = _orders[idx].copyWith(
      riderId: riderId,
      clearRiderId: riderId == null,
    );
    _notify();
    return _orders[idx];
  }

  @override
  Future<FoodOrder> opsCancel(
    String orderId, {
    String reason = 'Cancelled by support',
  }) async {
    return merchantReject(orderId, reason: reason);
  }

  @override
  Future<String> uploadApplicationMedia({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  }) async => 'local://$filename';

  @override
  Future<FoodApplication> submitApplication({
    required FoodApplicationKind kind,
    required String title,
    required String subcity,
    String? licenseMediaId,
  }) async {
    return FoodApplication(
      id: _id('app'),
      kind: kind,
      applicantUserId: 'local',
      applicantPhone: '+251000000000',
      title: title,
      subcity: subcity,
      status: FoodApplicationStatus.pending,
      licenseMediaId: licenseMediaId,
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<FoodApplication> resubmitApplication({
    required String applicationId,
    required FoodApplicationKind kind,
    required String title,
    required String subcity,
    String? licenseMediaId,
  }) async => submitApplication(
    kind: kind,
    title: title,
    subcity: subcity,
    licenseMediaId: licenseMediaId,
  );

  @override
  Future<List<FoodApplication>> myApplications() async => const [];

  @override
  Future<List<FoodApplication>> opsListApplications({
    String status = 'pending',
  }) async => const [];

  @override
  Future<void> opsApproveApplication(String id, {String? note}) async {}

  @override
  Future<void> opsReturnApplication(String id, {required String note}) async {}

  @override
  Future<void> opsRejectApplication(String id) async {}

  @override
  Future<FoodMerchant> setSelfDelivery(bool enabled) async {
    if (_merchants.isEmpty) throw StateError('No merchant');
    _merchants[0] = _merchants[0].copyWith(selfDelivery: enabled);
    _notify();
    return _merchants[0];
  }

  @override
  Future<List<DeliveryMember>> getMerchantRiders() async => const [];

  @override
  Future<List<DeliveryOrg>> getDeliveryPartners() async => const [
    DeliveryOrg(
      id: 'local-org',
      name: 'Local fleet',
      ownerUserId: 'local',
      deliveryFeeEtb: 70,
    ),
  ];

  @override
  Future<List<DeliveryOrg>> getDeliveryOptions(String merchantId) async =>
      getDeliveryPartners();

  @override
  Future<DeliveryOrg> setDeliveryFee(int deliveryFeeEtb) async => DeliveryOrg(
    id: 'local-org',
    name: 'Local fleet',
    ownerUserId: 'local',
    deliveryFeeEtb: deliveryFeeEtb,
  );

  @override
  Future<FoodMerchant> setMerchantDeliveryPartners(
    List<String> deliveryOrgIds,
  ) async {
    if (_merchants.isEmpty) throw StateError('No merchant');
    _merchants[0] = _merchants[0].copyWith(deliveryOrgIds: deliveryOrgIds);
    _notify();
    return _merchants[0];
  }

  @override
  Future<DeliveryMember> addMerchantRider(String phone) async =>
      DeliveryMember(riderUserId: _id('r'), phone: phone);

  @override
  Future<void> removeMerchantRider(String riderUserId) async {}

  @override
  Future<DeliveryOrg> getDeliveryOrg() async => const DeliveryOrg(
    id: 'local-org',
    name: 'Local fleet',
    ownerUserId: 'local',
  );

  @override
  Future<List<DeliveryMember>> getDeliveryMembers() async => const [];

  @override
  Future<DeliveryMember> addDeliveryMember(String phone) async =>
      DeliveryMember(riderUserId: _id('r'), phone: phone);

  @override
  Future<void> removeDeliveryMember(String riderUserId) async {}

  @override
  Future<List<FoodOrder>> getDeliveryActiveOrders() async => const [];

  @override
  Future<List<FoodActivityReportRow>> getDeliveryActivityReport({
    required DateTime from,
    required DateTime to,
  }) async => const [];

  @override
  Future<List<FoodOrder>> getDeliveryReportableOrders() async => const [];

  @override
  Future<CustomerReport> reportCustomer({
    required String orderId,
    String reason = 'customer_no_show',
    String? note,
  }) async {
    return CustomerReport(
      id: _id('rep'),
      orderId: orderId,
      customerId: 'local',
      reporterUserId: 'local',
      reporterKind: 'delivery_merchant',
      reason: reason,
      status: CustomerReportStatus.pending,
      note: note,
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<List<CustomerReport>> opsListReports({
    String status = 'pending',
  }) async => const [];

  @override
  Future<CustomerReport> opsReviewReport(
    String id, {
    required String action,
    String? message,
    String? note,
  }) async {
    return CustomerReport(
      id: id,
      orderId: id,
      customerId: 'local',
      reporterUserId: 'local',
      reporterKind: 'ops',
      reason: 'customer_no_show',
      status: switch (action) {
        'warn' => CustomerReportStatus.warned,
        'suspend' => CustomerReportStatus.suspended,
        _ => CustomerReportStatus.ignored,
      },
      note: note,
    );
  }
}
