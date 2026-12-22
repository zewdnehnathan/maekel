import 'dart:async';

import '../models/market_models.dart';

abstract class MarketRepository {
  List<MarketCategory> getCategories();
  List<String> getSubcities();
  MarketSeller? getSeller(String id);
  Future<MarketSellerRating> getSellerRating(String sellerId, String? buyerId);
  Future<void> rateSeller(String sellerId, String buyerId, int stars);
  MarketAd? getAd(String id);
  Future<MarketAd?> fetchAd(String id);
  List<MarketAd> searchAds(MarketFilters filters);
  List<MarketAd> getAdsForSeller(String sellerId);
  Set<String> getFavoriteIds(String userId);
  Future<void> toggleFavorite(String userId, String adId);
  Future<MarketAd> createAd({
    required String sellerId,
    required String categoryId,
    required String title,
    required String description,
    required int priceEtb,
    required AdCondition condition,
    required String subcity,
    required List<String> photoUrls,
    Map<String, String> attributes,
  });
  Future<MarketAd> updateAd(
    String adId, {
    String? categoryId,
    String? title,
    String? description,
    int? priceEtb,
    AdCondition? condition,
    String? subcity,
    List<String>? photoUrls,
    Map<String, String>? attributes,
  });
  Future<MarketAd> updateAdStatus(
    String adId, {
    required AdStatus status,
    String? rejectReason,
  });
  Future<void> deleteAd(String adId);
  Future<String> uploadPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  });
  Future<MarketSeller> getMySeller();
  Future<MarketSeller> updateMySeller({
    bool? showPhone,
    String? name,
    String? locationLabel,
  });
  Future<List<SellerNotification>> getNotifications();
  Future<MarketOpsQueue> getOpsQueue();
  Future<void> resolveReport({
    required String reportId,
    required String action,
    String? note,
  });
  Future<void> suspendSeller({
    required String sellerId,
    required bool suspended,
    String? note,
  });
  Future<String> revealPhone(String adId);
  Future<MarketConfig> getConfig();
  Future<MarketCategory> createCategory({
    String? id,
    required String name,
    required String iconName,
  });
  Future<MarketCategory> updateCategory(
    String categoryId, {
    String? name,
    String? iconName,
  });
  Future<MarketConfig> updateMarketConfig({required int maxActiveFreeAds});
  List<ChatThread> getThreadsForUser(String userId);
  List<ChatMessage> getMessages(String threadId);
  Future<ChatThread> openOrCreateThread({
    required String adId,
    required String buyerId,
  });
  Future<ChatMessage> sendMessage({
    required String threadId,
    required String senderId,
    required String body,
  });
  Future<AdReport> reportAd({
    required String adId,
    required String reporterId,
    required String reason,
  });
  Stream<void> get changes;
}

int compareAdsBySellerRating(
  MarketAd a,
  MarketAd b,
  Map<String, double> averages,
) {
  // An unrated seller sorts below even a one-star seller.
  final byRating = (averages[b.sellerId] ?? 0).compareTo(
    averages[a.sellerId] ?? 0,
  );
  if (byRating != 0) return byRating;
  final byDate = b.createdAt.compareTo(a.createdAt);
  return byDate == 0 ? a.id.compareTo(b.id) : byDate;
}

class InMemoryMarketRepository implements MarketRepository {
  InMemoryMarketRepository() {
    _seed();
  }

  final _controller = StreamController<void>.broadcast();
  final List<MarketCategory> _categories = [];
  final List<MarketSeller> _sellers = [];
  final Map<String, Map<String, int>> _sellerRatings = {};
  final List<MarketAd> _ads = [];
  final Map<String, Set<String>> _favorites = {};
  final List<ChatThread> _threads = [];
  final List<ChatMessage> _messages = [];
  final List<AdReport> _reports = [];
  final List<SellerNotification> _notifications = [];
  final List<AdReport> _openReports = [];
  final Map<String, int> _phoneRevealsToday = {};
  MarketConfig _config = const MarketConfig();
  int _seq = 100;

  static const subcities = [
    'Bole',
    'Kirkos',
    'Yeka',
    'Lideta',
    'Nifas Silk',
    'Akaki Kaliti',
    'Kolfe Keranyo',
    'Addis Ketema',
    'Arada',
    'Gulele',
  ];

  void _notify() => _controller.add(null);

  String _id(String prefix) {
    _seq += 1;
    return '$prefix-$_seq';
  }

  void _seed() {
    // Category taxonomy only — no demo sellers or ads.
    _categories.addAll(const [
      MarketCategory(id: 'phones', name: 'Phones & Tablets', iconName: 'phone'),
      MarketCategory(
        id: 'electronics',
        name: 'Electronics',
        iconName: 'devices',
      ),
      MarketCategory(id: 'vehicles', name: 'Vehicles', iconName: 'car'),
      MarketCategory(id: 'property', name: 'Property', iconName: 'home'),
      MarketCategory(
        id: 'furniture',
        name: 'Home & Furniture',
        iconName: 'chair',
      ),
      MarketCategory(id: 'fashion', name: 'Fashion', iconName: 'checkroom'),
    ]);
  }

  @override
  Stream<void> get changes => _controller.stream;

  @override
  List<MarketCategory> getCategories() => List.unmodifiable(_categories);

  @override
  List<String> getSubcities() => List.unmodifiable(subcities);

  @override
  Future<MarketSellerRating> getSellerRating(
    String sellerId,
    String? buyerId,
  ) async {
    final ratings = _sellerRatings[sellerId];
    if (ratings == null) return const MarketSellerRating(count: 0);
    return MarketSellerRating(
      count: ratings.length,
      average: ratings.values.reduce((a, b) => a + b) / ratings.length,
      myStars: ratings[buyerId],
    );
  }

  @override
  Future<void> rateSeller(String sellerId, String buyerId, int stars) async {
    RangeError.checkValueInInterval(stars, 1, 5, 'stars');
    if (sellerId == buyerId ||
        getSeller(sellerId)?.suspended != false ||
        !_ads.any(
          (ad) => ad.sellerId == sellerId && ad.status == AdStatus.approved,
        )) {
      throw StateError('Seller unavailable for rating');
    }
    (_sellerRatings[sellerId] ??= {})[buyerId] = stars;
    _notify();
  }

  @override
  MarketSeller? getSeller(String id) {
    for (final s in _sellers) {
      if (s.id == id) return s;
    }
    return null;
  }

  @override
  MarketAd? getAd(String id) {
    for (final ad in _ads) {
      if (ad.id == id) return ad;
    }
    return null;
  }

  @override
  List<MarketAd> searchAds(MarketFilters filters) {
    Iterable<MarketAd> result = _ads.where(
      (a) => a.status == AdStatus.approved,
    );

    if (filters.categoryId != null) {
      result = result.where((a) => a.categoryId == filters.categoryId);
    }
    if (filters.subcity != null && filters.subcity!.isNotEmpty) {
      result = result.where((a) => a.subcity == filters.subcity);
    }
    if (filters.condition != null) {
      result = result.where((a) => a.condition == filters.condition);
    }
    if (filters.minPrice != null) {
      result = result.where((a) => a.priceEtb >= filters.minPrice!);
    }
    if (filters.maxPrice != null) {
      result = result.where((a) => a.priceEtb <= filters.maxPrice!);
    }
    final q = filters.query.trim().toLowerCase();
    if (q.isNotEmpty) {
      result = result.where((a) {
        return a.title.toLowerCase().contains(q) ||
            a.description.toLowerCase().contains(q) ||
            a.subcity.toLowerCase().contains(q);
      });
    }

    final list = result.toList();
    switch (filters.sort) {
      case AdSort.topRated:
        final averages = _sellerRatings.map(
          (sellerId, ratings) => MapEntry(
            sellerId,
            ratings.values.reduce((a, b) => a + b) / ratings.length,
          ),
        );
        list.sort((a, b) => compareAdsBySellerRating(a, b, averages));
      case AdSort.newest:
        list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      case AdSort.priceLow:
        list.sort((a, b) => a.priceEtb.compareTo(b.priceEtb));
      case AdSort.priceHigh:
        list.sort((a, b) => b.priceEtb.compareTo(a.priceEtb));
    }
    return list;
  }

  @override
  List<MarketAd> getAdsForSeller(String sellerId) {
    final list = _ads.where((a) => a.sellerId == sellerId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  @override
  Set<String> getFavoriteIds(String userId) {
    return Set.unmodifiable(_favorites[userId] ?? {});
  }

  @override
  Future<void> toggleFavorite(String userId, String adId) async {
    final set = _favorites.putIfAbsent(userId, () => <String>{});
    if (!set.add(adId)) {
      set.remove(adId);
    }
    _notify();
  }

  @override
  Future<MarketAd> createAd({
    required String sellerId,
    required String categoryId,
    required String title,
    required String description,
    required int priceEtb,
    required AdCondition condition,
    required String subcity,
    required List<String> photoUrls,
    Map<String, String> attributes = const {},
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (photoUrls.isEmpty) {
      throw ArgumentError('At least one photo is required');
    }
    if (getSeller(sellerId) == null) {
      _sellers.add(
        MarketSeller(
          id: sellerId,
          name: 'You',
          phoneE164: sellerId.replaceFirst('user-', '+'),
          locationLabel: '$subcity, Addis Ababa',
        ),
      );
    }

    final activeCount = _ads
        .where(
          (a) =>
              a.sellerId == sellerId &&
              (a.status == AdStatus.approved || a.status == AdStatus.pending),
        )
        .length;
    if (activeCount >= _config.maxActiveFreeAds) {
      throw StateError(
        'Active ad limit reached (${_config.maxActiveFreeAds}).',
      );
    }

    final ad = MarketAd(
      id: _id('ad'),
      sellerId: sellerId,
      categoryId: categoryId,
      title: title.trim(),
      description: description.trim(),
      priceEtb: priceEtb,
      condition: condition,
      locationLabel: 'Addis Ababa',
      subcity: subcity,
      photoUrls: photoUrls,
      status: AdStatus.pending,
      createdAt: DateTime.now(),
      attributes: attributes,
    );
    _ads.insert(0, ad);
    _notifications.insert(
      0,
      SellerNotification(
        id: _id('note'),
        adId: ad.id,
        kind: 'moderation_submitted',
        title: 'Ad submitted',
        body: '"${ad.title}" is pending review.',
        createdAt: DateTime.now(),
      ),
    );
    _notify();
    return ad;
  }

  @override
  Future<MarketAd> updateAd(
    String adId, {
    String? categoryId,
    String? title,
    String? description,
    int? priceEtb,
    AdCondition? condition,
    String? subcity,
    List<String>? photoUrls,
    Map<String, String>? attributes,
  }) async {
    final idx = _ads.indexWhere((a) => a.id == adId);
    if (idx < 0) throw StateError('Ad not found');
    final current = _ads[idx];
    final material =
        title != null ||
        description != null ||
        priceEtb != null ||
        photoUrls != null ||
        categoryId != null;
    _ads[idx] = current.copyWith(
      categoryId: categoryId,
      title: title,
      description: description,
      priceEtb: priceEtb,
      condition: condition,
      subcity: subcity,
      photoUrls: photoUrls,
      attributes: attributes,
      status: material ? AdStatus.pending : current.status,
      clearRejectReason: material,
    );
    _notify();
    return _ads[idx];
  }

  @override
  Future<MarketAd> updateAdStatus(
    String adId, {
    required AdStatus status,
    String? rejectReason,
  }) async {
    final idx = _ads.indexWhere((a) => a.id == adId);
    if (idx < 0) {
      throw StateError('Ad not found');
    }
    _ads[idx] = _ads[idx].copyWith(
      status: status,
      rejectReason: rejectReason,
      clearRejectReason: rejectReason == null && status != AdStatus.rejected,
    );
    final ad = _ads[idx];
    if (status == AdStatus.approved || status == AdStatus.rejected) {
      _notifications.insert(
        0,
        SellerNotification(
          id: _id('note'),
          adId: ad.id,
          kind: status == AdStatus.approved
              ? 'moderation_approved'
              : 'moderation_rejected',
          title: status == AdStatus.approved ? 'Ad approved' : 'Ad declined',
          body: status == AdStatus.approved
              ? '"${ad.title}" is now live.'
              : (rejectReason ?? 'Your ad was declined.'),
          createdAt: DateTime.now(),
        ),
      );
    }
    _notify();
    return _ads[idx];
  }

  @override
  Future<void> deleteAd(String adId) async {
    _ads.removeWhere((a) => a.id == adId);
    _notify();
  }

  @override
  Future<String> uploadPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return 'https://images.unsplash.com/photo-1560472355-536de3962603?w=800';
  }

  @override
  Future<MarketSeller> getMySeller() async {
    return _sellers.first;
  }

  @override
  Future<MarketSeller> updateMySeller({
    bool? showPhone,
    String? name,
    String? locationLabel,
  }) async {
    final idx = 0;
    _sellers[idx] = _sellers[idx].copyWith(
      showPhone: showPhone,
      name: name,
      locationLabel: locationLabel,
    );
    _notify();
    return _sellers[idx];
  }

  @override
  Future<List<SellerNotification>> getNotifications() async {
    return List.unmodifiable(_notifications);
  }

  @override
  Future<MarketAd?> fetchAd(String id) async => getAd(id);

  @override
  Future<MarketOpsQueue> getOpsQueue() async {
    final pending = _ads.where((a) => a.status == AdStatus.pending).toList();
    return MarketOpsQueue(
      pendingAds: pending,
      reports: _openReports
          .map(
            (r) => MarketReportItem(
              id: r.id,
              adId: r.adId,
              adTitle: getAd(r.adId)?.title ?? 'Ad',
              sellerId: getAd(r.adId)?.sellerId ?? '',
              reporterId: r.reporterId,
              reason: r.reason,
              createdAt: r.createdAt,
            ),
          )
          .toList(),
      suspendedSellers: _sellers.where((s) => s.suspended).toList(),
    );
  }

  @override
  Future<void> resolveReport({
    required String reportId,
    required String action,
    String? note,
  }) async {
    _openReports.removeWhere((r) => r.id == reportId);
    _notify();
  }

  @override
  Future<void> suspendSeller({
    required String sellerId,
    required bool suspended,
    String? note,
  }) async {
    final idx = _sellers.indexWhere((s) => s.id == sellerId);
    if (idx >= 0) {
      _sellers[idx] = _sellers[idx].copyWith(suspended: suspended);
    }
    _notify();
  }

  @override
  Future<String> revealPhone(String adId) async {
    final ad = getAd(adId);
    if (ad == null) throw StateError('Ad not found');
    final seller = getSeller(ad.sellerId);
    if (seller == null || !seller.showPhone) {
      throw StateError('Phone hidden');
    }
    final key = DateTime.now().toIso8601String().substring(0, 10);
    final used = _phoneRevealsToday[key] ?? 0;
    if (used >= _config.phoneRevealDailyLimit) {
      throw StateError('Daily call limit reached');
    }
    _phoneRevealsToday[key] = used + 1;
    return seller.phoneE164;
  }

  @override
  Future<MarketConfig> getConfig() async => _config;

  @override
  @override
  Future<MarketCategory> createCategory({
    String? id,
    required String name,
    required String iconName,
  }) async {
    final trimmed = name.trim();
    final slug = (id?.trim().isNotEmpty == true)
        ? id!.trim().toLowerCase()
        : trimmed
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
              .replaceAll(RegExp(r'^-+|-+$'), '');
    if (slug.isEmpty) {
      throw StateError('Could not build a category id from the name');
    }
    if (_categories.any((c) => c.id == slug)) {
      throw StateError('Category id already exists');
    }
    final created = MarketCategory(id: slug, name: trimmed, iconName: iconName);
    _categories.add(created);
    _notify();
    return created;
  }

  @override
  Future<MarketCategory> updateCategory(
    String categoryId, {
    String? name,
    String? iconName,
  }) async {
    final idx = _categories.indexWhere((c) => c.id == categoryId);
    if (idx < 0) throw StateError('Category not found');
    final current = _categories[idx];
    final updated = MarketCategory(
      id: current.id,
      name: name ?? current.name,
      iconName: iconName ?? current.iconName,
    );
    _categories[idx] = updated;
    _notify();
    return updated;
  }

  @override
  Future<MarketConfig> updateMarketConfig({
    required int maxActiveFreeAds,
  }) async {
    _config = MarketConfig(
      maxActiveFreeAds: maxActiveFreeAds,
      phoneRevealDailyLimit: _config.phoneRevealDailyLimit,
    );
    _notify();
    return _config;
  }

  @override
  List<ChatThread> getThreadsForUser(String userId) {
    final list =
        _threads
            .where((t) => t.buyerId == userId || t.sellerId == userId)
            .toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  List<ChatMessage> getMessages(String threadId) {
    final list = _messages.where((m) => m.threadId == threadId).toList()
      ..sort((a, b) => a.sentAt.compareTo(b.sentAt));
    return list;
  }

  @override
  Future<ChatThread> openOrCreateThread({
    required String adId,
    required String buyerId,
  }) async {
    final ad = getAd(adId);
    if (ad == null) throw StateError('Ad not found');
    if (ad.sellerId == buyerId) {
      throw StateError('Cannot chat on your own ad');
    }

    for (final t in _threads) {
      if (t.adId == adId && t.buyerId == buyerId) return t;
    }

    final thread = ChatThread(
      id: _id('thread'),
      adId: adId,
      buyerId: buyerId,
      sellerId: ad.sellerId,
      updatedAt: DateTime.now(),
    );
    _threads.insert(0, thread);
    _messages.add(
      ChatMessage(
        id: _id('msg'),
        threadId: thread.id,
        senderId: 'system',
        body: 'Safety tip: Meet in a public place. Inspect before you pay. Maekel never asks for fees via chat.',
        sentAt: DateTime.now(),
      ),
    );
    _notify();
    return thread;
  }

  @override
  Future<ChatMessage> sendMessage({
    required String threadId,
    required String senderId,
    required String body,
  }) async {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Message empty');
    }
    final idx = _threads.indexWhere(
      (t) =>
          t.id == threadId && (t.buyerId == senderId || t.sellerId == senderId),
    );
    if (idx < 0) throw StateError('Thread not found');
    final msg = ChatMessage(
      id: _id('msg'),
      threadId: threadId,
      senderId: senderId,
      body: trimmed,
      sentAt: DateTime.now(),
    );
    _messages.add(msg);
    _threads[idx] = _threads[idx].copyWith(
      updatedAt: msg.sentAt,
      lastMessage: msg.body,
    );
    _notify();
    return msg;
  }

  @override
  Future<AdReport> reportAd({
    required String adId,
    required String reporterId,
    required String reason,
  }) async {
    final report = AdReport(
      id: _id('report'),
      adId: adId,
      reporterId: reporterId,
      reason: reason.trim(),
      createdAt: DateTime.now(),
    );
    _reports.add(report);
    _openReports.add(report);
    _notify();
    return report;
  }
}
