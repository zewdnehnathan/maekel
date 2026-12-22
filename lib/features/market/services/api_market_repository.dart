import 'dart:async';

import '../../../core/network/api_client.dart';
import '../models/market_models.dart';
import 'market_repository.dart';

/// HTTP market repo with an in-memory cache seeded from the gateway catalogs.
class ApiMarketRepository implements MarketRepository {
  ApiMarketRepository(this._client) {
    _seedLocalCatalog();
    unawaited(refreshCatalog());
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(refreshCatalog(silent: true));
    });
  }

  final ApiClient _client;
  final _controller = StreamController<void>.broadcast();
  Timer? _poll;
  String? _authedUserId;

  final List<MarketCategory> _categories = [];
  final List<MarketSeller> _sellers = [];
  final List<MarketAd> _ads = [];
  final Map<String, double> _sellerRatingAverages = {};
  final List<String> _subcities = List.of(InMemoryMarketRepository.subcities);
  final Set<String> _favoriteIds = {};
  final List<ChatThread> _threads = [];
  final Map<String, List<ChatMessage>> _messages = {};
  String? _threadsCursor;
  bool _threadsPaginationInitialized = false;
  bool _threadsLoadingMore = false;
  final Map<String, String?> _messageCursors = {};
  final List<SellerNotification> _notifications = [];
  String? _searchCursor;
  String? _searchKey;
  final Set<String> _searchAdIds = {};
  final List<String> _searchOrder = [];
  bool _searchHasMore = false;
  bool _searchLoading = false;
  MarketFilters _activeFilters = const MarketFilters();
  String? _myAdsCursor;
  bool _myAdsHasMore = false;
  bool _myAdsLoading = false;
  bool _myAdsPaginationInitialized = false;
  String? _favoritesCursor;
  bool _favoritesHasMore = false;
  bool _favoritesLoading = false;
  MarketSeller? _mySeller;
  MarketConfig _config = const MarketConfig();

  void dispose() {
    _poll?.cancel();
    _controller.close();
  }

  void _notify() => _controller.add(null);

  /// Clears signed-in private cache (my ads, favorites, threads).
  void clearAuthed() {
    _authedUserId = null;
    _favoriteIds.clear();
    _threads.clear();
    _messages.clear();
    _threadsCursor = null;
    _threadsPaginationInitialized = false;
    _messageCursors.clear();
    _notifications.clear();
    _mySeller = null;
    _myAdsCursor = null;
    _myAdsHasMore = false;
    _myAdsPaginationInitialized = false;
    _favoritesCursor = null;
    _favoritesHasMore = false;
    _notify();
  }

  Future<void> _mergeMyAds({bool resetPagination = false}) async {
    final myAds = await _client.get(
      '/v1/market/my-ads',
      auth: true,
      query: {'limit': '24'},
    );
    if (resetPagination || !_myAdsPaginationInitialized) {
      _myAdsCursor = (myAds as Map)['next'] as String?;
      _myAdsHasMore = _myAdsCursor != null;
      _myAdsPaginationInitialized = true;
    }
    for (final raw in (myAds['items'] as List).cast<Map<String, dynamic>>()) {
      final ad = _parseAd(raw);
      final idx = _ads.indexWhere((a) => a.id == ad.id);
      if (idx >= 0) {
        _ads[idx] = ad;
      } else {
        _ads.add(ad);
      }
    }
  }

  Future<void> refreshInbox() async {
    await _refreshThreads();
    _notify();
  }

  Future<void> _refreshThreads() async {
    final threads = await _client.get(
      '/v1/chat/threads',
      auth: true,
      query: {'limit': '24'},
    );
    final items = ((threads as Map)['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseThread)
        .toList();
    final ids = items.map((thread) => thread.id).toSet();
    final existing = List<ChatThread>.of(_threads);
    _threads
      ..clear()
      ..addAll(items)
      ..addAll(existing.where((thread) => !ids.contains(thread.id)));
    if (!_threadsPaginationInitialized) {
      _threadsCursor = threads['next'] as String?;
      _threadsPaginationInitialized = true;
    }
  }

  bool get hasMoreThreads => _threadsCursor != null;
  Future<void> loadMoreThreads() async {
    final cursor = _threadsCursor;
    if (cursor == null || _threadsLoadingMore) return;
    _threadsLoadingMore = true;
    try {
      final raw = await _client.get(
        '/v1/chat/threads',
        auth: true,
        query: {'limit': '24', 'cursor': cursor},
      ) as Map<String, dynamic>;
      final items = ((raw['items'] as List).cast<Map<String, dynamic>>())
          .map(_parseThread)
          .toList();
      final ids = _threads.map((thread) => thread.id).toSet();
      _threads.addAll(items.where((thread) => !ids.contains(thread.id)));
      _threadsCursor = raw['next'] as String?;
      _notify();
    } finally {
      _threadsLoadingMore = false;
    }
  }

  Future<void> refreshCatalog({bool silent = false}) async {
    try {
      final catsRaw = await _client.get('/v1/market/categories');
      final sellersRaw = await _client.get('/v1/market/sellers');
      final subRaw = await _client.get('/v1/market/subcities');

      _categories
        ..clear()
        ..addAll(
          ((catsRaw as Map)['items'] as List).cast<Map<String, dynamic>>().map(
            _parseCategory,
          ),
        );
      _sellers
        ..clear()
        ..addAll(
          ((sellersRaw as Map)['items'] as List)
              .cast<Map<String, dynamic>>()
              .map(_parseSeller),
        );
      final subs = ((subRaw as Map)['items'] as List).cast<String>();
      if (subs.isNotEmpty) {
        _subcities
          ..clear()
          ..addAll(subs);
      }

      // Public catalog wipe must not drop the seller's non-approved ads,
      // and threads should stay fresh for inbox / chat.
      if (_authedUserId != null) {
        try {
          await _mergeMyAds();
          await _refreshThreads();
          if (_mySeller != null) {
            _upsertSeller(_mySeller!);
          }
        } catch (_) {
          // Keep catalog even if authed merge fails (token expired, etc.).
        }
      }
      await _refreshSearchHead(notify: false);
      _notify();
    } catch (_) {
      if (!silent) {
        // Keep local seed if gateway is down.
      }
    }
  }

  String _filtersKey(MarketFilters f) => [
    f.query.trim(),
    f.categoryId ?? '',
    f.subcity ?? '',
    f.condition?.name ?? '',
    f.minPrice?.toString() ?? '',
    f.maxPrice?.toString() ?? '',
    f.sort.name,
  ].join('|');

  Future<void> _refreshSearchHead({bool notify = true}) async {
    final key = _filtersKey(_activeFilters);
    final raw = await _client.get(
      '/v1/market/ads',
      query: _filterQuery(_activeFilters),
    );
    if (_filtersKey(_activeFilters) != key) return;
    final items = ((raw as Map)['items'] as List).cast<Map<String, dynamic>>();
    if (_searchKey == null || _searchKey != key) {
      _searchAdIds.clear();
      _searchOrder.clear();
      _searchCursor = raw['next'] as String?;
      _searchHasMore = _searchCursor != null;
    }
    for (final item in items) {
      final ad = _parseAd(item);
      _searchAdIds.add(ad.id);
      final idx = _ads.indexWhere((cached) => cached.id == ad.id);
      if (idx == -1) {
        _ads.add(ad);
      } else {
        _ads[idx] = ad;
      }
      if (item['sellerRatingAverage'] is num) {
        _sellerRatingAverages[ad.sellerId] =
            (item['sellerRatingAverage'] as num).toDouble();
      }
    }
    final headIds = items.map((item) => item['id'] as String).toList();
    final headSet = headIds.toSet();
    _searchOrder
      ..clear()
      ..addAll(headIds)
      ..addAll(
        _searchAdIds.where(
          (id) => !headSet.contains(id) && !_searchOrder.contains(id),
        ),
      );
    _searchKey = key;
    if (notify) _notify();
  }

  Map<String, String> _filterQuery(MarketFilters f, {String? cursor}) => {
    'limit': '24',
    'sort': f.sort.name,
    if (f.query.trim().isNotEmpty) 'query': f.query.trim(),
    if (f.categoryId != null) 'categoryId': f.categoryId!,
    if (f.subcity != null) 'subcity': f.subcity!,
    if (f.condition != null) 'condition': f.condition!.name,
    if (f.minPrice != null) 'minPrice': '${f.minPrice}',
    if (f.maxPrice != null) 'maxPrice': '${f.maxPrice}',
    if (cursor != null) 'cursor': cursor,
  };

  Future<void> loadSearchPage(
    MarketFilters filters, {
    bool reset = false,
    bool notify = true,
  }) async {
    final key = _filtersKey(filters);
    if (_searchLoading || (!reset && !_searchHasMore && _searchKey == key))
      return;
    if (!reset && _searchKey != key) reset = true;
    _activeFilters = filters;
    _searchLoading = true;
    try {
      final cursor = reset ? null : _searchCursor;
      final raw = await _client.get(
        '/v1/market/ads',
        query: _filterQuery(filters, cursor: cursor),
      );
      final items = ((raw as Map)['items'] as List)
          .cast<Map<String, dynamic>>();
      if (reset) {
        _searchAdIds.clear();
        _searchOrder.clear();
        _ads.removeWhere(
          (ad) =>
              ad.status == AdStatus.approved &&
              !_favoriteIds.contains(ad.id) &&
              ad.sellerId != _authedUserId,
        );
        _sellerRatingAverages.clear();
      }
      for (final item in items) {
        final ad = _parseAd(item);
        if (_searchAdIds.add(ad.id)) _searchOrder.add(ad.id);
        final idx = _ads.indexWhere((a) => a.id == ad.id);
        if (idx == -1)
          _ads.add(ad);
        else
          _ads[idx] = ad;
        if (item['sellerRatingAverage'] is num) {
          _sellerRatingAverages[ad.sellerId] =
              (item['sellerRatingAverage'] as num).toDouble();
        }
      }
      _searchKey = key;
      _searchCursor = raw['next'] as String?;
      _searchHasMore = _searchCursor != null;
      if (notify) _notify();
    } finally {
      _searchLoading = false;
    }
  }

  bool get hasMoreSearch => _searchHasMore;
  Future<void> ensureSearchPage(MarketFilters filters) {
    if (_searchKey == _filtersKey(filters)) return Future.value();
    return loadSearchPage(filters, reset: true).catchError((_) {});
  }

  Future<void> loadMoreSearch(MarketFilters filters) => loadSearchPage(filters);

  bool get hasMoreMyAds => _myAdsHasMore;
  Future<void> loadMoreMyAds() async {
    if (!_myAdsHasMore || _myAdsLoading || _myAdsCursor == null) return;
    _myAdsLoading = true;
    try {
      final raw = await _client.get(
        '/v1/market/my-ads',
        auth: true,
        query: {'limit': '24', 'cursor': _myAdsCursor!},
      ) as Map<String, dynamic>;
      for (final item in (raw['items'] as List).cast<Map<String, dynamic>>()) {
        final ad = _parseAd(item);
        final idx = _ads.indexWhere((a) => a.id == ad.id);
        if (idx == -1)
          _ads.add(ad);
        else
          _ads[idx] = ad;
      }
      _myAdsCursor = raw['next'] as String?;
      _myAdsHasMore = _myAdsCursor != null;
      _notify();
    } finally {
      _myAdsLoading = false;
    }
  }

  bool get hasMoreFavorites => _favoritesHasMore;
  Future<void> loadMoreFavorites() async {
    if (!_favoritesHasMore || _favoritesLoading || _favoritesCursor == null)
      return;
    _favoritesLoading = true;
    try {
      final raw = await _client.get(
        '/v1/market/favorites',
        auth: true,
        query: {'limit': '24', 'cursor': _favoritesCursor!},
      ) as Map<String, dynamic>;
      for (final item in (raw['items'] as List).cast<Map<String, dynamic>>()) {
        final ad = _parseAd(item);
        _favoriteIds.add(ad.id);
        final idx = _ads.indexWhere((a) => a.id == ad.id);
        if (idx == -1)
          _ads.add(ad);
        else
          _ads[idx] = ad;
      }
      _favoritesCursor = raw['next'] as String?;
      _favoritesHasMore = _favoritesCursor != null;
      _notify();
    } finally {
      _favoritesLoading = false;
    }
  }

  Future<void> refreshAuthed(String userId) async {
    _authedUserId = userId;
    try {
      final favs = await _client.get(
        '/v1/market/favorites',
        auth: true,
        query: {'limit': '24'},
      );
      _favoritesCursor = (favs as Map)['next'] as String?;
      _favoritesHasMore = _favoritesCursor != null;
      _favoriteIds
        ..clear()
        ..addAll(
          (favs['items'] as List).cast<Map<String, dynamic>>().map(
            (a) => a['id'] as String,
          ),
        );
      for (final item in (favs['items'] as List).cast<Map<String, dynamic>>()) {
        final ad = _parseAd(item);
        final idx = _ads.indexWhere((cached) => cached.id == ad.id);
        if (idx == -1) {
          _ads.add(ad);
        } else {
          _ads[idx] = ad;
        }
      }

      await _mergeMyAds(resetPagination: true);
      await _refreshThreads();

      try {
        final sellerRaw = await _client.get('/v1/market/me/seller', auth: true);
        _mySeller = _parseSeller(sellerRaw as Map<String, dynamic>);
        _upsertSeller(_mySeller!);
      } catch (_) {}

      try {
        final notes = await _client.get(
          '/v1/market/me/notifications',
          auth: true,
        );
        _notifications
          ..clear()
          ..addAll(
            ((notes as Map)['items'] as List).cast<Map<String, dynamic>>().map(
              _parseNotification,
            ),
          );
      } catch (_) {}

      try {
        final cfg = await _client.get('/v1/market/config');
        _config = _parseConfig(cfg as Map<String, dynamic>);
      } catch (_) {}

      _notify();
    } catch (_) {
      // Ignore until signed in.
    }
  }

  @override
  Stream<void> get changes => _controller.stream;

  @override
  List<MarketCategory> getCategories() => List.unmodifiable(_categories);

  @override
  List<String> getSubcities() => List.unmodifiable(_subcities);

  @override
  Future<MarketSellerRating> getSellerRating(
    String sellerId,
    String? buyerId,
  ) async {
    final raw = await _client.get(
      '/v1/market/sellers/$sellerId/rating',
      auth: buyerId != null,
    ) as Map<String, dynamic>;
    return MarketSellerRating(
      count: raw['count'] as int,
      average: (raw['average'] as num?)?.toDouble(),
      myStars: raw['myStars'] as int?,
    );
  }

  @override
  Future<void> rateSeller(String sellerId, String buyerId, int stars) async {
    await _client.put(
      '/v1/market/sellers/$sellerId/rating',
      auth: true,
      body: {'stars': stars},
    );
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
    for (final a in _ads) {
      if (a.id == id) return a;
    }
    return null;
  }

  @override
  Future<MarketAd?> fetchAd(String id) async {
    try {
      final raw =
          await _client.get('/v1/market/ads/$id') as Map<String, dynamic>;
      final ad = _parseAd(raw);
      final idx = _ads.indexWhere((a) => a.id == ad.id);
      if (idx >= 0) {
        _ads[idx] = ad;
      } else {
        _ads.add(ad);
      }
      // Ensure seller is cached for detail (phone redact rules apply).
      try {
        final sellerRaw = await _client.get(
          '/v1/market/sellers/${ad.sellerId}',
        ) as Map<String, dynamic>;
        _upsertSeller(_parseSeller(sellerRaw));
      } catch (_) {}
      _notify();
      return ad;
    } catch (_) {
      return getAd(id);
    }
  }

  @override
  List<MarketAd> searchAds(MarketFilters filters) {
    if (_searchKey != null && _searchKey == _filtersKey(filters)) {
      return _searchOrder
          .map(getAd)
          .whereType<MarketAd>()
          .where((ad) => ad.status == AdStatus.approved)
          .toList();
    }
    Iterable<MarketAd> result = _ads.where(
      (a) =>
          a.status == AdStatus.approved &&
          (_searchKey == null || _searchAdIds.contains(a.id)),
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
        list.sort(
          (a, b) => compareAdsBySellerRating(a, b, _sellerRatingAverages),
        );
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
  Set<String> getFavoriteIds(String userId) => Set.unmodifiable(_favoriteIds);

  @override
  Future<void> toggleFavorite(String userId, String adId) async {
    final raw = await _client.post(
      '/v1/market/favorites/$adId/toggle',
      auth: true,
    ) as Map<String, dynamic>;
    final favorited = raw['favorited'] as bool? ?? false;
    if (favorited) {
      _favoriteIds.add(adId);
    } else {
      _favoriteIds.remove(adId);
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
    final raw = await _client.post(
      '/v1/market/ads',
      auth: true,
      body: {
        'categoryId': categoryId,
        'title': title,
        'description': description,
        'priceEtb': priceEtb,
        'condition': condition.name,
        'subcity': subcity,
        'photoUrls': photoUrls,
        'attributes': attributes,
      },
    ) as Map<String, dynamic>;
    final ad = _parseAd(raw);
    _ads.insert(0, ad);
    await refreshAuthed(sellerId);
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
    final raw = await _client.patch(
      '/v1/market/ads/$adId',
      auth: true,
      body: {
        if (categoryId != null) 'categoryId': categoryId,
        if (title != null) 'title': title,
        if (description != null) 'description': description,
        if (priceEtb != null) 'priceEtb': priceEtb,
        if (condition != null) 'condition': condition.name,
        if (subcity != null) 'subcity': subcity,
        if (photoUrls != null) 'photoUrls': photoUrls,
        if (attributes != null) 'attributes': attributes,
      },
    ) as Map<String, dynamic>;
    final ad = _parseAd(raw);
    final idx = _ads.indexWhere((a) => a.id == adId);
    if (idx >= 0) {
      _ads[idx] = ad;
    } else {
      _ads.add(ad);
    }
    _notify();
    return ad;
  }

  @override
  Future<MarketAd> updateAdStatus(
    String adId, {
    required AdStatus status,
    String? rejectReason,
  }) async {
    final raw = await _client.patch(
      '/v1/market/ads/$adId/status',
      auth: true,
      body: {
        'status': status.name,
        if (rejectReason != null) 'rejectReason': rejectReason,
      },
    ) as Map<String, dynamic>;
    final ad = _parseAd(raw);
    final idx = _ads.indexWhere((a) => a.id == adId);
    if (idx >= 0) {
      _ads[idx] = ad;
    } else {
      _ads.add(ad);
    }
    _notify();
    return ad;
  }

  @override
  Future<void> deleteAd(String adId) async {
    await _client.delete('/v1/market/ads/$adId', auth: true);
    _ads.removeWhere((a) => a.id == adId);
    _notify();
  }

  @override
  Future<String> uploadPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  }) async {
    final raw = await _client.postMultipart(
      '/v1/market/media',
      bytes: bytes,
      filename: filename,
      contentType: contentType,
      auth: true,
    ) as Map<String, dynamic>;
    return raw['url'] as String;
  }

  @override
  Future<MarketSeller> getMySeller() async {
    final raw = await _client.get(
      '/v1/market/me/seller',
      auth: true,
    ) as Map<String, dynamic>;
    _mySeller = _parseSeller(raw);
    _upsertSeller(_mySeller!);
    _notify();
    return _mySeller!;
  }

  @override
  Future<MarketSeller> updateMySeller({
    bool? showPhone,
    String? name,
    String? locationLabel,
  }) async {
    final raw = await _client.patch(
      '/v1/market/me/seller',
      auth: true,
      body: {
        if (showPhone != null) 'showPhone': showPhone,
        if (name != null) 'name': name,
        if (locationLabel != null) 'locationLabel': locationLabel,
      },
    ) as Map<String, dynamic>;
    _mySeller = _parseSeller(raw);
    _upsertSeller(_mySeller!);
    _notify();
    return _mySeller!;
  }

  @override
  Future<List<SellerNotification>> getNotifications() async {
    final raw = await _client.get('/v1/market/me/notifications', auth: true);
    _notifications
      ..clear()
      ..addAll(
        ((raw as Map)['items'] as List).cast<Map<String, dynamic>>().map(
          _parseNotification,
        ),
      );
    _notify();
    return List.unmodifiable(_notifications);
  }

  @override
  Future<MarketOpsQueue> getOpsQueue() async {
    final raw = await _client.get(
      '/v1/market/ops/queue',
      auth: true,
    ) as Map<String, dynamic>;
    final pending = ((raw['pendingAds'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseAd)
        .toList();
    for (final ad in pending) {
      final idx = _ads.indexWhere((a) => a.id == ad.id);
      if (idx >= 0) {
        _ads[idx] = ad;
      } else {
        _ads.add(ad);
      }
    }
    final reports = ((raw['reports'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseReportItem)
        .toList();
    final suspended = ((raw['suspendedSellers'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseSeller)
        .toList();
    for (final seller in suspended) {
      _upsertSeller(seller);
    }
    _notify();
    return MarketOpsQueue(
      pendingAds: pending,
      reports: reports,
      suspendedSellers: suspended,
    );
  }

  @override
  Future<void> resolveReport({
    required String reportId,
    required String action,
    String? note,
  }) async {
    await _client.post(
      '/v1/market/ops/reports/$reportId/resolve',
      auth: true,
      body: {'action': action, if (note != null) 'note': note},
    );
  }

  @override
  Future<void> suspendSeller({
    required String sellerId,
    required bool suspended,
    String? note,
  }) async {
    await _client.post(
      '/v1/market/ops/sellers/$sellerId/suspend',
      auth: true,
      body: {'suspended': suspended, if (note != null) 'note': note},
    );
  }

  @override
  Future<String> revealPhone(String adId) async {
    final raw = await _client.post(
      '/v1/market/ads/$adId/reveal-phone',
      auth: true,
    ) as Map<String, dynamic>;
    return raw['phoneE164'] as String;
  }

  @override
  Future<MarketConfig> getConfig() async {
    final raw = await _client.get('/v1/market/config');
    _config = _parseConfig(raw as Map<String, dynamic>);
    return _config;
  }

  @override
  Future<MarketCategory> createCategory({
    String? id,
    required String name,
    required String iconName,
  }) async {
    final raw = await _client.post(
      '/v1/market/ops/categories',
      auth: true,
      body: {
        if (id != null && id.trim().isNotEmpty) 'id': id.trim(),
        'name': name.trim(),
        'iconName': iconName,
      },
    ) as Map<String, dynamic>;
    final created = _parseCategory(raw);
    final idx = _categories.indexWhere((c) => c.id == created.id);
    if (idx >= 0) {
      _categories[idx] = created;
    } else {
      _categories.add(created);
    }
    _categories.sort((a, b) => a.name.compareTo(b.name));
    _notify();
    return created;
  }

  @override
  Future<MarketCategory> updateCategory(
    String categoryId, {
    String? name,
    String? iconName,
  }) async {
    final raw = await _client.patch(
      '/v1/market/ops/categories/$categoryId',
      auth: true,
      body: {
        if (name != null) 'name': name,
        if (iconName != null) 'iconName': iconName,
      },
    ) as Map<String, dynamic>;
    final updated = _parseCategory(raw);
    final idx = _categories.indexWhere((c) => c.id == categoryId);
    if (idx >= 0) {
      _categories[idx] = updated;
    } else {
      _categories.add(updated);
    }
    _notify();
    return updated;
  }

  @override
  Future<MarketConfig> updateMarketConfig({
    required int maxActiveFreeAds,
  }) async {
    final raw = await _client.patch(
      '/v1/market/ops/config',
      auth: true,
      body: {'maxActiveFreeAds': maxActiveFreeAds},
    ) as Map<String, dynamic>;
    _config = MarketConfig(
      maxActiveFreeAds:
          (raw['maxActiveFreeAds'] as num?)?.toInt() ?? maxActiveFreeAds,
      phoneRevealDailyLimit: _config.phoneRevealDailyLimit,
    );
    _notify();
    return _config;
  }

  void _upsertSeller(MarketSeller seller) {
    final idx = _sellers.indexWhere((s) => s.id == seller.id);
    if (idx >= 0) {
      _sellers[idx] = seller;
    } else {
      _sellers.add(seller);
    }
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
    return List.unmodifiable(_messages[threadId] ?? const []);
  }

  @override
  Future<ChatThread> openOrCreateThread({
    required String adId,
    required String buyerId,
  }) async {
    final raw = await _client.post(
      '/v1/market/ads/$adId/chat',
      auth: true,
    ) as Map<String, dynamic>;
    final threadId = raw['threadId'] as String;
    await _refreshThreads();
    await loadMessages(threadId);
    _notify();
    return _threads.firstWhere((t) => t.id == threadId);
  }

  @override
  Future<ChatMessage> sendMessage({
    required String threadId,
    required String senderId,
    required String body,
  }) async {
    final raw = await _client.post(
      '/v1/chat/threads/$threadId/messages',
      auth: true,
      body: {'body': body},
    ) as Map<String, dynamic>;
    final msg = _parseMessage(raw);
    final list = _messages.putIfAbsent(threadId, () => []);
    list.add(msg);
    final idx = _threads.indexWhere((t) => t.id == threadId);
    if (idx >= 0) {
      _threads[idx] = _threads[idx].copyWith(
        updatedAt: msg.sentAt,
        lastMessage: msg.body,
      );
    }
    _notify();
    return msg;
  }

  @override
  Future<AdReport> reportAd({
    required String adId,
    required String reporterId,
    required String reason,
  }) async {
    final raw = await _client.post(
      '/v1/market/ads/$adId/report',
      auth: true,
      body: {'reason': reason},
    ) as Map<String, dynamic>;
    return AdReport(
      id: raw['id'] as String,
      adId: adId,
      reporterId: reporterId,
      reason: reason.trim(),
      createdAt: DateTime.now(),
    );
  }

  Future<void> loadMessages(
    String threadId, {
    bool read = false,
    bool older = false,
  }) async {
    final cursor = older ? _messageCursors[threadId] : null;
    if (older && cursor == null) return;
    final raw = await _client.get(
      '/v1/chat/threads/$threadId/messages',
      auth: true,
      query: {
        'limit': '50',
        'read': '$read',
        if (cursor != null) 'cursor': cursor,
      },
    );
    final index = _threads.indexWhere((t) => t.id == threadId);
    if (read && index >= 0)
      _threads[index] = _threads[index].copyWith(unread: 0);
    final fresh = ((raw as Map)['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(_parseMessage)
        .toList();
    if (older || !_messageCursors.containsKey(threadId)) {
      _messageCursors[threadId] = raw['next'] as String?;
    }
    final existing = _messages[threadId] ?? const <ChatMessage>[];
    if (older) {
      final ids = existing.map((message) => message.id).toSet();
      _messages[threadId] = [
        ...fresh.where((message) => !ids.contains(message.id)),
        ...existing,
      ];
    } else {
      final freshIds = fresh.map((message) => message.id).toSet();
      _messages[threadId] = [
        ...existing.where((message) => !freshIds.contains(message.id)),
        ...fresh,
      ];
    }
    _notify();
  }

  bool hasMoreMessages(String threadId) => _messageCursors[threadId] != null;

  void _seedLocalCatalog() {
    // Category taxonomy fallback until API refresh; no demo sellers/ads.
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

  MarketCategory _parseCategory(Map<String, dynamic> j) {
    return MarketCategory(
      id: j['id'] as String,
      name: j['name'] as String,
      iconName: (j['iconName'] ?? j['icon_name']) as String,
    );
  }

  MarketSeller _parseSeller(Map<String, dynamic> j) {
    return MarketSeller(
      id: j['id'] as String,
      name: j['name'] as String,
      phoneE164: j['phoneE164'] as String,
      locationLabel: (j['locationLabel'] as String?) ?? 'Addis Ababa',
      showPhone: (j['showPhone'] as bool?) ?? true,
      suspended: (j['suspended'] as bool?) ?? false,
    );
  }

  SellerNotification _parseNotification(Map<String, dynamic> j) {
    return SellerNotification(
      id: j['id'] as String,
      adId: j['adId'] as String?,
      kind: j['kind'] as String,
      title: j['title'] as String,
      body: j['body'] as String,
      createdAt: DateTime.parse(j['createdAt'].toString()),
      readAt: j['readAt'] == null
          ? null
          : DateTime.tryParse(j['readAt'].toString()),
    );
  }

  MarketReportItem _parseReportItem(Map<String, dynamic> j) {
    return MarketReportItem(
      id: j['id'] as String,
      adId: j['adId'] as String,
      adTitle: (j['adTitle'] as String?) ?? 'Ad',
      sellerId: (j['sellerId'] as String?) ?? '',
      reporterId: (j['reporterId'] as String?) ?? '',
      reason: j['reason'] as String,
      status: (j['status'] as String?) ?? 'open',
      createdAt: DateTime.parse(j['createdAt'].toString()),
    );
  }

  MarketConfig _parseConfig(Map<String, dynamic> j) {
    return MarketConfig(
      maxActiveFreeAds: (j['maxActiveFreeAds'] as num?)?.toInt() ?? 5,
      phoneRevealDailyLimit:
          (j['phoneRevealDailyLimit'] as num?)?.toInt() ?? 10,
    );
  }

  MarketAd _parseAd(Map<String, dynamic> j) {
    final attrsRaw = j['attributes'];
    final attrs = <String, String>{};
    if (attrsRaw is Map) {
      attrsRaw.forEach((k, v) => attrs['$k'] = '$v');
    }
    return MarketAd(
      id: j['id'] as String,
      sellerId: j['sellerId'] as String,
      categoryId: j['categoryId'] as String,
      title: j['title'] as String,
      description: j['description'] as String,
      priceEtb: (j['priceEtb'] as num).toInt(),
      condition: AdCondition.values.byName(j['condition'] as String),
      locationLabel: j['locationLabel'] as String,
      subcity: j['subcity'] as String,
      photoUrls: (j['photoUrls'] as List).cast<String>(),
      status: AdStatus.values.byName(j['status'] as String),
      createdAt: DateTime.parse(j['createdAt'].toString()),
      rejectReason: j['rejectReason'] as String?,
      attributes: attrs,
    );
  }

  ChatThread _parseThread(Map<String, dynamic> j) {
    return ChatThread(
      id: j['id'] as String,
      adId: j['adId'] as String,
      buyerId: j['buyerId'] as String,
      sellerId: j['sellerId'] as String,
      unread: j['unread'] as int? ?? 0,
      lastMessage: j['lastMessage'] as String?,
      updatedAt: DateTime.parse(j['updatedAt'].toString()),
    );
  }

  ChatMessage _parseMessage(Map<String, dynamic> j) {
    return ChatMessage(
      id: j['id'] as String,
      threadId: j['threadId'] as String,
      senderId: j['senderId'] as String,
      body: j['body'] as String,
      read: j['read'] == true,
      sentAt: DateTime.parse(j['sentAt'].toString()),
    );
  }
}
