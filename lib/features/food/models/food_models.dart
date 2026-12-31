import '../../../l10n/app_localizations.dart';

enum MerchantKind { restaurant, grocery }

enum OrderStatus {
  placed,
  confirmed,
  preparing,
  ready,
  pickedUp,
  onTheWay,
  delivered,
  cancelled,
}

enum PaymentMethod { cashOnDelivery }

class DeliveryAddress {
  const DeliveryAddress({
    required this.label,
    required this.subcity,
    required this.details,
    this.latitude,
    this.longitude,
  });

  final String label;
  final String subcity;
  final String details;
  final double? latitude;
  final double? longitude;
}

class SavedPlace {
  const SavedPlace({
    required this.id,
    required this.label,
    required this.subcity,
    required this.details,
    this.latitude,
    this.longitude,
  });

  final String id;
  final String label;
  final String subcity;
  final String details;
  final double? latitude;
  final double? longitude;
}

class MenuModifier {
  const MenuModifier({
    required this.id,
    required this.name,
    required this.priceEtb,
  });

  final String id;
  final String name;
  final int priceEtb;
}

class MenuItem {
  const MenuItem({
    required this.id,
    required this.merchantId,
    required this.name,
    required this.description,
    required this.priceEtb,
    required this.photoUrl,
    required this.available,
    this.modifiers = const [],
  });

  final String id;
  final String merchantId;
  final String name;
  final String description;
  final int priceEtb;
  final String photoUrl;
  final bool available;
  final List<MenuModifier> modifiers;
}

class FoodMerchant {
  const FoodMerchant({
    required this.id,
    required this.name,
    required this.kind,
    required this.subcity,
    required this.isOpen,
    required this.etaMinutes,
    required this.deliveryFeeEtb,
    required this.minOrderEtb,
    required this.rating,
    required this.coverUrl,
    required this.hoursLabel,
    this.ownerUserId,
    this.ownerPhone,
    this.selfDelivery = false,
    this.coverageSubcities = const [],
    this.deliveryOrgIds = const [],
    this.pickupLat,
    this.pickupLng,
  });

  final String id;
  final String name;
  final MerchantKind kind;
  final String subcity;
  final bool isOpen;
  final int etaMinutes;
  final int deliveryFeeEtb;
  final int minOrderEtb;
  final double rating;
  final String coverUrl;
  final String hoursLabel;
  final String? ownerUserId;
  final String? ownerPhone;
  final bool selfDelivery;
  final List<String> coverageSubcities;
  final List<String> deliveryOrgIds;
  final double? pickupLat;
  final double? pickupLng;

  bool covers(String pinSubcity) {
    if (coverageSubcities.isEmpty) return subcity == pinSubcity;
    return coverageSubcities.contains(pinSubcity);
  }

  FoodMerchant copyWith({
    bool? isOpen,
    String? ownerUserId,
    String? ownerPhone,
    bool? selfDelivery,
    List<String>? deliveryOrgIds,
    double? pickupLat,
    double? pickupLng,
    bool clearOwner = false,
  }) {
    return FoodMerchant(
      id: id,
      name: name,
      kind: kind,
      subcity: subcity,
      isOpen: isOpen ?? this.isOpen,
      etaMinutes: etaMinutes,
      deliveryFeeEtb: deliveryFeeEtb,
      minOrderEtb: minOrderEtb,
      rating: rating,
      coverUrl: coverUrl,
      hoursLabel: hoursLabel,
      ownerUserId: clearOwner ? null : (ownerUserId ?? this.ownerUserId),
      ownerPhone: clearOwner ? null : (ownerPhone ?? this.ownerPhone),
      selfDelivery: selfDelivery ?? this.selfDelivery,
      coverageSubcities: coverageSubcities,
      deliveryOrgIds: deliveryOrgIds ?? this.deliveryOrgIds,
      pickupLat: pickupLat ?? this.pickupLat,
      pickupLng: pickupLng ?? this.pickupLng,
    );
  }
}

class CartLine {
  const CartLine({
    required this.item,
    required this.quantity,
    this.selectedModifierIds = const [],
  });

  final MenuItem item;
  final int quantity;
  final List<String> selectedModifierIds;

  int get unitPrice {
    var total = item.priceEtb;
    for (final mod in item.modifiers) {
      if (selectedModifierIds.contains(mod.id)) {
        total += mod.priceEtb;
      }
    }
    return total;
  }

  int get lineTotal => unitPrice * quantity;

  CartLine copyWith({int? quantity, List<String>? selectedModifierIds}) {
    return CartLine(
      item: item,
      quantity: quantity ?? this.quantity,
      selectedModifierIds: selectedModifierIds ?? this.selectedModifierIds,
    );
  }
}

class FoodCart {
  const FoodCart({this.merchantId, this.lines = const []});

  final String? merchantId;
  final List<CartLine> lines;

  int get subtotalEtb =>
      lines.fold<int>(0, (sum, line) => sum + line.lineTotal);

  bool get isEmpty => lines.isEmpty;

  FoodCart copyWith({String? merchantId, List<CartLine>? lines}) {
    return FoodCart(
      merchantId: merchantId ?? this.merchantId,
      lines: lines ?? this.lines,
    );
  }
}

class FoodActivityReportRow {
  const FoodActivityReportRow({
    required this.orderId,
    required this.createdAt,
    required this.status,
    required this.subtotalEtb,
    required this.deliveryFeeEtb,
    required this.merchantName,
    this.deliveryDistanceKm,
  });

  final String orderId;
  final DateTime createdAt;
  final OrderStatus status;
  final int subtotalEtb;
  final int deliveryFeeEtb;
  final String merchantName;
  final double? deliveryDistanceKm;

  int get orderTotalEtb => subtotalEtb + deliveryFeeEtb;
}

class FoodOrder {
  const FoodOrder({
    required this.id,
    required this.customerId,
    required this.merchantId,
    required this.lines,
    required this.address,
    required this.notes,
    required this.subtotalEtb,
    required this.deliveryFeeEtb,
    required this.paymentMethod,
    required this.status,
    required this.deliveryOtp,
    required this.createdAt,
    this.cancelledAt,
    this.riderId,
    this.rejectReason,
    this.customerPhone,
    this.pickupMerchant,
    this.deliveryOrgId,
    this.deliveryDistanceKm,
  });

  final String id;
  final String customerId;
  final String merchantId;
  final List<CartLine> lines;
  final DeliveryAddress address;
  final String notes;
  final int subtotalEtb;
  final int deliveryFeeEtb;
  final PaymentMethod paymentMethod;
  final OrderStatus status;
  final String deliveryOtp;
  final DateTime createdAt;
  final DateTime? cancelledAt;
  final String? riderId;
  final String? deliveryOrgId;
  final double? deliveryDistanceKm;
  final String? rejectReason;
  final String? customerPhone;
  final FoodMerchant? pickupMerchant;

  int get grandTotalEtb => subtotalEtb + deliveryFeeEtb;

  bool get canCancel =>
      status == OrderStatus.placed || status == OrderStatus.confirmed;

  FoodOrder copyWith({
    OrderStatus? status,
    DateTime? cancelledAt,
    String? riderId,
    String? deliveryOrgId,
    double? deliveryDistanceKm,
    String? rejectReason,
    bool clearRiderId = false,
  }) {
    return FoodOrder(
      id: id,
      customerId: customerId,
      merchantId: merchantId,
      lines: lines,
      address: address,
      notes: notes,
      subtotalEtb: subtotalEtb,
      deliveryFeeEtb: deliveryFeeEtb,
      paymentMethod: paymentMethod,
      status: status ?? this.status,
      deliveryOtp: deliveryOtp,
      createdAt: createdAt,
      cancelledAt: cancelledAt ?? this.cancelledAt,
      riderId: clearRiderId ? null : (riderId ?? this.riderId),
      deliveryOrgId: deliveryOrgId ?? this.deliveryOrgId,
      deliveryDistanceKm: deliveryDistanceKm ?? this.deliveryDistanceKm,
      rejectReason: rejectReason ?? this.rejectReason,
      customerPhone: customerPhone,
      pickupMerchant: pickupMerchant,
    );
  }
}

class RiderJobs {
  const RiderJobs({required this.available, required this.active});

  final List<FoodOrder> available;
  final List<FoodOrder> active;
}

class FoodOpsBoard {
  const FoodOpsBoard({required this.orders, required this.merchants});

  final List<FoodOrder> orders;
  final List<FoodMerchant> merchants;
}

extension OrderStatusLabel on OrderStatus {
  String get label {
    switch (this) {
      case OrderStatus.placed:
        return 'Placed';
      case OrderStatus.confirmed:
        return 'Confirmed';
      case OrderStatus.preparing:
        return 'Preparing';
      case OrderStatus.ready:
        return 'Ready for pickup';
      case OrderStatus.pickedUp:
        return 'Picked up';
      case OrderStatus.onTheWay:
        return 'On the way';
      case OrderStatus.delivered:
        return 'Delivered';
      case OrderStatus.cancelled:
        return 'Cancelled';
    }
  }

  String localized(AppLocalizations l10n) {
    switch (this) {
      case OrderStatus.placed:
        return l10n.foodStatusPlaced;
      case OrderStatus.confirmed:
        return l10n.foodStatusConfirmed;
      case OrderStatus.preparing:
        return l10n.foodStatusPreparing;
      case OrderStatus.ready:
        return l10n.foodStatusReadyPickup;
      case OrderStatus.pickedUp:
        return l10n.foodStatusPickedUp;
      case OrderStatus.onTheWay:
        return l10n.foodStatusOnTheWay;
      case OrderStatus.delivered:
        return l10n.foodStatusDelivered;
      case OrderStatus.cancelled:
        return l10n.foodStatusCancelled;
    }
  }
}

extension MerchantKindLabel on MerchantKind {
  String get label =>
      this == MerchantKind.restaurant ? 'Restaurants' : 'Groceries';

  String localized(AppLocalizations l10n) => this == MerchantKind.restaurant
      ? l10n.foodRestaurants
      : l10n.foodGroceries;
}

enum FoodApplicationKind { restaurant, deliveryOrg }

enum FoodApplicationStatus { pending, needsChanges, approved, rejected }

class FoodApplication {
  const FoodApplication({
    required this.id,
    required this.kind,
    required this.applicantUserId,
    required this.applicantPhone,
    required this.title,
    required this.subcity,
    required this.status,
    this.licenseMediaId,
    this.reviewNote,
    this.createdAt,
  });

  final String id;
  final FoodApplicationKind kind;
  final String applicantUserId;
  final String applicantPhone;
  final String title;
  final String subcity;
  final FoodApplicationStatus status;
  final String? licenseMediaId;
  final String? reviewNote;
  final DateTime? createdAt;

  bool get canResubmit => status == FoodApplicationStatus.needsChanges;
}

class DeliveryOrg {
  const DeliveryOrg({
    required this.id,
    required this.name,
    required this.ownerUserId,
    this.ownerPhone,
    this.isActive = true,
    this.deliveryFeeEtb = 70,
    this.riderCount = 0,
  });

  final String id;
  final String name;
  final String ownerUserId;
  final String? ownerPhone;
  final bool isActive;
  final int deliveryFeeEtb;
  final int riderCount;
}

class FoodDeliveryQuote {
  const FoodDeliveryQuote({
    required this.distanceKm,
    required this.rateEtbPerKm,
    required this.feeEtb,
    this.distanceMethod = 'straight_line',
  });

  final double distanceKm;
  final int rateEtbPerKm;
  final int feeEtb;
  final String distanceMethod;
}

class DeliveryMember {
  const DeliveryMember({required this.riderUserId, required this.phone});

  final String riderUserId;
  final String phone;
}

enum CustomerReportStatus { pending, warned, suspended, ignored }

class CustomerReport {
  const CustomerReport({
    required this.id,
    required this.orderId,
    required this.customerId,
    required this.reporterUserId,
    required this.reporterKind,
    required this.reason,
    required this.status,
    this.note,
    this.reviewNote,
    this.createdAt,
  });

  final String id;
  final String orderId;
  final String customerId;
  final String reporterUserId;
  final String reporterKind;
  final String reason;
  final CustomerReportStatus status;
  final String? note;
  final String? reviewNote;
  final DateTime? createdAt;
}
