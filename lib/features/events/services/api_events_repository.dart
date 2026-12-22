import 'dart:async';
import 'dart:typed_data';

import '../../../core/network/api_client.dart';
import '../models/events_models.dart';
import 'events_repository.dart';

class ApiEventsRepository implements EventsRepository {
  ApiEventsRepository(this._client) {
    unawaited(refreshCatalog());
  }

  final ApiClient _client;
  final _controller = StreamController<void>.broadcast();

  List<EventCategory> _categories = const [];
  List<String> _subcities = const [
    'Bole',
    'Kirkos',
    'Yeka',
    'Lideta',
    'Nifas Silk',
    'Addis Ketema',
    'Arada',
    'Gulele',
  ];
  final Map<String, MaekelEvent> _events = {};
  List<MaekelEvent> _catalog = const [];
  List<MaekelEvent> _myEvents = const [];
  List<EventTicket> _myTickets = const [];
  List<EventChatThread> _eventChats = const [];
  EventFilters _lastFilters = const EventFilters();
  String? _catalogCursor;
  bool _catalogHasMore = false;
  bool _catalogLoadingMore = false;
  String? _myEventsCursor;
  String? _myTicketsCursor;
  String? _eventChatsCursor;
  bool _privatePagesInitialized = false;
  final Map<String, String?> _attendeeCursors = {};
  final Map<String, String?> _reservationMessageCursors = {};
  List<MaekelEvent> _opsPending = const [];
  List<MaekelEvent> _opsLive = const [];
  List<EventHostReport> _opsReports = const [];
  String? _opsPendingCursor;
  String? _opsLiveCursor;
  String? _opsReportsCursor;
  bool _opsInitialized = false;

  @override
  String? hostWarning;
  @override
  bool hostSuspended = false;

  int _authGeneration = 0;

  @override
  Stream<void> get changes => _controller.stream;

  void _notify() {
    if (!_controller.isClosed) _controller.add(null);
  }

  @override
  void dispose() {
    _controller.close();
  }

  @override
  List<EventCategory> getCategories() => _categories;

  @override
  List<String> getSubcities() => _subcities;

  @override
  List<MaekelEvent> getCatalog() => _catalog;

  @override
  List<MaekelEvent> getMyEvents() => _myEvents;

  @override
  List<EventTicket> getMyTickets() => _myTickets;

  @override
  List<EventChatThread> getEventChats() => _eventChats;

  @override
  MaekelEvent? getEvent(String id) => _events[id];

  @override
  Future<void> refreshCatalog({EventFilters? filters}) async {
    final f = filters ?? _lastFilters;
    _lastFilters = f;
    try {
      final catsRaw = await _client.get('/v1/events/categories');
      _categories = ((catsRaw['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(
            (j) => EventCategory(
              id: j['id'] as String,
              name: j['name'] as String,
              iconName: (j['iconName'] as String?) ?? 'event',
            ),
          )
          .toList();
    } catch (_) {}

    try {
      final subRaw = await _client.get('/v1/events/subcities');
      final items = ((subRaw['items'] as List?) ?? const [])
          .map((e) => '$e')
          .toList();
      if (items.isNotEmpty) _subcities = items;
    } catch (_) {}

    final query = <String, String>{'limit': '24'};
    if (f.query.trim().isNotEmpty) query['query'] = f.query.trim();
    if (f.categoryId != null) query['categoryId'] = f.categoryId!;
    if (f.subcity != null) query['subcity'] = f.subcity!;

    final raw = await _client.get('/v1/events/events', query: query);
    final items = ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseEvent)
        .toList();
    _catalog = items;
    _catalogCursor = raw['next'] as String?;
    _catalogHasMore = _catalogCursor != null;
    for (final e in items) {
      if (!_myEvents.any((mine) => mine.id == e.id)) _events[e.id] = e;
    }
    _notify();
  }

  bool get hasMoreCatalog => _catalogHasMore;

  Future<void> loadMoreCatalog() async {
    if (_catalogLoadingMore || !_catalogHasMore || _catalogCursor == null)
      return;
    _catalogLoadingMore = true;
    try {
      final f = _lastFilters;
      final query = <String, String>{'limit': '24', 'cursor': _catalogCursor!};
      if (f.query.trim().isNotEmpty) query['query'] = f.query.trim();
      if (f.categoryId != null) query['categoryId'] = f.categoryId!;
      if (f.subcity != null) query['subcity'] = f.subcity!;
      final raw = await _client.get('/v1/events/events', query: query);
      final items = ((raw['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseEvent)
          .toList();
      _catalog = [..._catalog, ...items];
      for (final event in items) {
        if (!_myEvents.any((mine) => mine.id == event.id))
          _events[event.id] = event;
      }
      _catalogCursor = raw['next'] as String?;
      _catalogHasMore = _catalogCursor != null;
      _notify();
    } finally {
      _catalogLoadingMore = false;
    }
  }

  @override
  Future<void> refreshAuthed() async {
    final generation = _authGeneration;
    try {
      final mine = await _client.get(
        '/v1/events/my-events',
        auth: true,
        query: {'limit': '24'},
      );
      if (generation != _authGeneration) return;
      hostWarning = mine['warning'] as String?;
      hostSuspended = mine['suspended'] == true;
      final freshEvents = ((mine['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseEvent)
          .toList();
      _myEvents = _mergeById(_myEvents, freshEvents, (event) => event.id);
      if (!_privatePagesInitialized) _myEventsCursor = mine['next'] as String?;
      for (final e in freshEvents) {
        _events[e.id] = e;
      }
    } catch (_) {
      if (generation != _authGeneration) return;
      _myEvents = const [];
      hostWarning = null;
      hostSuspended = false;
    }

    try {
      final tickets = await _client.get(
        '/v1/events/my-tickets',
        auth: true,
        query: {'limit': '24'},
      );
      if (generation != _authGeneration) return;
      final freshTickets = ((tickets['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseTicket)
          .toList();
      _myTickets = _mergeById(_myTickets, freshTickets, (ticket) => ticket.id);
      if (!_privatePagesInitialized)
        _myTicketsCursor = tickets['next'] as String?;
    } catch (_) {
      if (generation != _authGeneration) return;
      _myTickets = const [];
    }

    try {
      final chats = await _client.get(
        '/v1/events/reservations/chats',
        auth: true,
        query: {'limit': '24'},
      );
      if (generation != _authGeneration) return;
      final freshChats = ((chats['items'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseEventChat)
          .toList();
      _eventChats = _mergeById(
        _eventChats,
        freshChats,
        (chat) => chat.ticketId,
      );
      if (!_privatePagesInitialized)
        _eventChatsCursor = chats['next'] as String?;
    } catch (_) {
      if (generation != _authGeneration) return;
      _eventChats = const [];
    }
    _privatePagesInitialized = true;
    _notify();
  }

  EventChatThread _parseEventChat(Map<String, dynamic> j) => EventChatThread(
    ticketId: j['ticketId'] as String,
    eventId: j['eventId'] as String,
    eventTitle: (j['eventTitle'] as String?) ?? 'Event',
    isHost: j['isHost'] == true,
    unread: (j['unread'] as num?)?.toInt() ?? 0,
    participantName:
        (j['participantName'] as String?)?.trim().isNotEmpty == true
        ? (j['participantName'] as String).trim()
        : (j['isHost'] == true ? 'Attendee' : 'Event host'),
  );

  List<T> _mergeById<T>(
    List<T> existing,
    List<T> fresh,
    String Function(T) idOf,
  ) {
    final freshIds = fresh.map(idOf).toSet();
    return [
      ...fresh,
      ...existing.where((item) => !freshIds.contains(idOf(item))),
    ];
  }

  bool get hasMoreMyEvents => _myEventsCursor != null;
  bool get hasMoreMyTickets => _myTicketsCursor != null;
  bool get hasMoreEventChats => _eventChatsCursor != null;

  Future<void> loadMoreMyEvents() => _loadMorePrivateEvents();
  Future<void> _loadMorePrivateEvents() async {
    final cursor = _myEventsCursor;
    if (cursor == null) return;
    final raw = await _client.get(
      '/v1/events/my-events',
      auth: true,
      query: {'limit': '24', 'cursor': cursor},
    );
    final items = ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseEvent)
        .toList();
    _myEvents = _mergeById(_myEvents, items, (event) => event.id);
    _myEventsCursor = raw['next'] as String?;
    for (final event in items) _events[event.id] = event;
    _notify();
  }

  Future<void> loadMoreMyTickets() async {
    final cursor = _myTicketsCursor;
    if (cursor == null) return;
    final raw = await _client.get(
      '/v1/events/my-tickets',
      auth: true,
      query: {'limit': '24', 'cursor': cursor},
    );
    final items = ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseTicket)
        .toList();
    _myTickets = _mergeById(_myTickets, items, (ticket) => ticket.id);
    _myTicketsCursor = raw['next'] as String?;
    _notify();
  }

  Future<void> loadMoreEventChats() async {
    final cursor = _eventChatsCursor;
    if (cursor == null) return;
    final raw = await _client.get(
      '/v1/events/reservations/chats',
      auth: true,
      query: {'limit': '24', 'cursor': cursor},
    );
    final items = ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseEventChat)
        .toList();
    _eventChats = _mergeById(_eventChats, items, (chat) => chat.ticketId);
    _eventChatsCursor = raw['next'] as String?;
    _notify();
  }

  @override
  void clearAuthed() {
    _authGeneration++;
    hostWarning = null;
    hostSuspended = false;
    _events
      ..clear()
      ..addEntries(_catalog.map((e) => MapEntry(e.id, e)));
    _myEvents = const [];
    _myTickets = const [];
    _eventChats = const [];
    _myEventsCursor = null;
    _myTicketsCursor = null;
    _eventChatsCursor = null;
    _privatePagesInitialized = false;
    _attendeeCursors.clear();
    _reservationMessageCursors.clear();
    _notify();
  }

  @override
  Future<MaekelEvent> createEvent({
    required String categoryId,
    required String title,
    required String description,
    required String venueName,
    required String venueAddress,
    required String subcity,
    required DateTime startsAt,
    DateTime? endsAt,
    required int capacity,
    required int priceEtb,
    required EventPaymentMode paymentMode,
    List<String> imageUrls = const [],
    List<String> licenceIds = const [],
  }) async {
    final raw = await _client.post(
      '/v1/events/events',
      auth: true,
      body: {
        'categoryId': categoryId,
        'title': title,
        'description': description,
        'venueName': venueName,
        'venueAddress': venueAddress,
        'subcity': subcity,
        'startsAt': startsAt.toUtc().toIso8601String(),
        if (endsAt != null) 'endsAt': endsAt.toUtc().toIso8601String(),
        'capacity': capacity,
        'priceEtb': priceEtb,
        'paymentMode': paymentModeApi(paymentMode),
        if (licenceIds.isNotEmpty) 'licenceIds': licenceIds,
        if (imageUrls.isNotEmpty) 'imageUrls': imageUrls,
        if (imageUrls.isNotEmpty) 'coverUrl': imageUrls.first,
      },
    ) as Map<String, dynamic>;
    final event = _parseEvent(raw);
    _events[event.id] = event;
    await refreshAuthed();
    return event;
  }

  @override
  Future<MaekelEvent> updateEvent(
    String id, {
    String? categoryId,
    String? title,
    String? description,
    String? venueName,
    String? venueAddress,
    String? subcity,
    DateTime? startsAt,
    DateTime? endsAt,
    int? capacity,
    int? priceEtb,
    EventPaymentMode? paymentMode,
    List<String>? imageUrls,
    List<String>? licenceIds,
  }) async {
    final raw = await _client.patch(
      '/v1/events/events/$id',
      auth: true,
      body: {
        if (categoryId != null) 'categoryId': categoryId,
        if (title != null) 'title': title,
        if (description != null) 'description': description,
        if (venueName != null) 'venueName': venueName,
        if (venueAddress != null) 'venueAddress': venueAddress,
        if (subcity != null) 'subcity': subcity,
        if (startsAt != null) 'startsAt': startsAt.toUtc().toIso8601String(),
        if (endsAt != null) 'endsAt': endsAt.toUtc().toIso8601String(),
        if (capacity != null) 'capacity': capacity,
        if (priceEtb != null) 'priceEtb': priceEtb,
        if (paymentMode != null) 'paymentMode': paymentModeApi(paymentMode),
        if (imageUrls != null) 'imageUrls': imageUrls,
        if (licenceIds != null) 'licenceIds': licenceIds,
        if (imageUrls != null && imageUrls.isNotEmpty)
          'coverUrl': imageUrls.first,
        if (imageUrls != null && imageUrls.isEmpty) 'coverUrl': null,
      },
    ) as Map<String, dynamic>;
    final event = _parseEvent(raw);
    _events[event.id] = event;
    await refreshAuthed();
    await refreshCatalog();
    return event;
  }

  @override
  Future<String> uploadPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  }) async {
    final raw = await _client.postMultipart(
      '/v1/events/media',
      bytes: bytes,
      filename: filename,
      contentType: contentType,
      auth: true,
    ) as Map<String, dynamic>;
    return raw['url'] as String;
  }

  @override
  Future<MaekelEvent> updateEventStatus(
    String id, {
    required EventStatus status,
    String? reason,
  }) async {
    final raw = await _client.patch(
      '/v1/events/events/$id/status',
      auth: true,
      body: {
        'status': eventStatusApi(status),
        if (reason != null) 'reason': reason,
      },
    ) as Map<String, dynamic>;
    final event = _parseEvent(raw);
    _events[event.id] = event;
    await refreshAuthed();
    await refreshCatalog();
    return event;
  }

  @override
  Future<EventTicket> rsvp(String eventId, {int qty = 1}) async {
    final raw = await _client.post(
      '/v1/events/events/$eventId/rsvp',
      auth: true,
      body: {'qty': qty},
    ) as Map<String, dynamic>;
    final ticket = _parseTicket(raw);
    await refreshAuthed();
    await refreshCatalog();
    return ticket;
  }

  @override
  Future<void> cancelRsvp(String eventId) async {
    await _client.post('/v1/events/events/$eventId/cancel-rsvp', auth: true);
    await refreshAuthed();
    await refreshCatalog();
  }

  @override
  Future<List<EventAttendee>> getAttendees(
    String eventId, {
    bool more = false,
  }) async {
    final cursor = more ? _attendeeCursors[eventId] : null;
    if (more && cursor == null) return const [];
    final raw = await _client.get(
      '/v1/events/events/$eventId/attendees',
      auth: true,
      query: {'limit': '50', if (cursor != null) 'cursor': cursor},
    ) as Map<String, dynamic>;
    _attendeeCursors[eventId] = raw['next'] as String?;
    final code = raw['checkInCode'] as String?;
    final event = _events[eventId];
    if (event != null && code != null) {
      _events[eventId] = MaekelEvent(
        id: event.id,
        organizerId: event.organizerId,
        organizerName: event.organizerName,
        organizerPhone: event.organizerPhone,
        categoryId: event.categoryId,
        categoryName: event.categoryName,
        title: event.title,
        description: event.description,
        venueName: event.venueName,
        venueAddress: event.venueAddress,
        subcity: event.subcity,
        startsAt: event.startsAt,
        endsAt: event.endsAt,
        capacity: event.capacity,
        ticketsSold: (raw['ticketsSold'] as num?)?.toInt() ?? event.ticketsSold,
        priceEtb: event.priceEtb,
        paymentMode: event.paymentMode,
        status: event.status,
        coverUrl: event.coverUrl,
        imageUrls: event.imageUrls,
        licenceIds: event.licenceIds,
        checkInCode: code,
        rejectionReason: event.rejectionReason,
        createdAt: event.createdAt,
        updatedAt: event.updatedAt,
      );

      _notify();
    }
    return ((raw['items'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(
          (j) => EventAttendee(
            id: j['id'] as String,
            eventId: j['eventId'] as String,
            userId: j['userId'] as String,
            qty: (j['qty'] as num).toInt(),
            status: parseTicketStatus(j['status'] as String? ?? 'reserved'),
            ticketCode: j['ticketCode'] as String,
            guestCodes: List<String>.from(j['guestCodes'] ?? const []),
            admitted: List<String>.from(j['admitted'] ?? const []),
            unread: j['unread'] as int? ?? 0,
            review: j['review'] as String?,
            createdAt: parseDt(j['createdAt']) ?? DateTime.now(),
            doorId: j['doorId'] as String?,
            checkedInAt: parseDt(j['checkedInAt']),
            checkedInBy: j['checkedInBy'] as String?,
          ),
        )
        .toList();
  }

  bool hasMoreAttendees(String eventId) => _attendeeCursors[eventId] != null;

  @override
  Future<String?> getCheckInCode(String eventId) async {
    final attendees = await getAttendees(eventId);
    // ignore: unused_local_variable
    final _ = attendees;
    return _events[eventId]?.checkInCode;
  }

  @override
  Future<bool> checkIn(
    String eventId, {
    String? ticketCode,
    String? ticketId,
    required String doorId,
  }) async {
    final result = await _client.post(
      '/v1/events/events/$eventId/check-in',
      auth: true,
      body: {
        if (ticketCode != null) 'ticketCode': ticketCode,
        if (ticketId != null) 'ticketId': ticketId,
        'doorId': doorId.trim(),
      },
    );
    return result['alreadyCheckedIn'] != true;
  }

  @override
  Future<EventsOpsQueue> getOpsQueue() async {
    final raw = await _client.get(
      '/v1/events/ops/queue',
      auth: true,
      query: {'limit': '24'},
    ) as Map<String, dynamic>;
    final pending = ((raw['pending'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseEvent)
        .toList();
    final live = ((raw['live'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseEvent)
        .toList();
    final reports = ((raw['reports'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_parseHostReport)
        .toList();
    _opsPending = _mergeById(_opsPending, pending, (event) => event.id);
    _opsLive = _mergeById(_opsLive, live, (event) => event.id);
    _opsReports = _mergeById(_opsReports, reports, (report) => report.id);
    if (!_opsInitialized) {
      _opsPendingCursor = raw['nextPending'] as String?;
      _opsLiveCursor = raw['nextLive'] as String?;
      _opsReportsCursor = raw['nextReports'] as String?;
      _opsInitialized = true;
    }
    return EventsOpsQueue(
      pending: _opsPending,
      live: _opsLive,
      reports: _opsReports,
    );
  }

  bool get hasMoreOpsPending => _opsPendingCursor != null;
  bool get hasMoreOpsLive => _opsLiveCursor != null;
  bool get hasMoreOpsReports => _opsReportsCursor != null;

  Future<EventsOpsQueue> loadMoreOpsQueue(String section) async {
    final cursor = switch (section) {
      'pending' => _opsPendingCursor,
      'live' => _opsLiveCursor,
      _ => _opsReportsCursor,
    };
    if (cursor == null)
      return EventsOpsQueue(
        pending: _opsPending,
        live: _opsLive,
        reports: _opsReports,
      );
    final raw = await _client.get(
      '/v1/events/ops/queue',
      auth: true,
      query: {'limit': '24', '${section}Cursor': cursor},
    );
    if (section == 'pending') {
      final items = ((raw['pending'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseEvent)
          .toList();
      _opsPending = _mergeById(_opsPending, items, (event) => event.id);
      _opsPendingCursor = raw['nextPending'] as String?;
    } else if (section == 'live') {
      final items = ((raw['live'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseEvent)
          .toList();
      _opsLive = _mergeById(_opsLive, items, (event) => event.id);
      _opsLiveCursor = raw['nextLive'] as String?;
    } else {
      final items = ((raw['reports'] as List?) ?? const [])
          .cast<Map<String, dynamic>>()
          .map(_parseHostReport)
          .toList();
      _opsReports = _mergeById(_opsReports, items, (report) => report.id);
      _opsReportsCursor = raw['nextReports'] as String?;
    }
    return EventsOpsQueue(
      pending: _opsPending,
      live: _opsLive,
      reports: _opsReports,
    );
  }

  @override
  Future<void> suspendOrganizer(
    String organizerId, {
    bool suspended = true,
  }) async {
    await _client.post(
      '/v1/events/ops/organizers/$organizerId/suspend',
      auth: true,
      body: {'suspended': suspended},
    );
  }

  @override
  Future<String> uploadScreenshot({
    required EventScreenshotPurpose purpose,
    required Uint8List bytes,
    required String filename,
    required String contentType,
  }) async {
    final raw = await _client.postMultipart(
      '/v1/events/media',
      query: {'scope': purpose.name},
      bytes: bytes,
      filename: filename,
      contentType: contentType,
      auth: true,
    ) as Map<String, dynamic>;
    return raw['id'] as String;
  }

  @override
  Future<Uint8List> getScreenshot(String id) =>
      _client.getBytes('/v1/events/media/private/$id', auth: true);

  @override
  Future<List<ReservationMessage>> getReservationMessages(
    String ticketId, {
    bool read = false,
    bool older = false,
  }) async {
    final cursor = older ? _reservationMessageCursors[ticketId] : null;
    if (older && cursor == null) return const [];
    final raw = await _client.get(
      '/v1/events/reservations/$ticketId/messages',
      auth: true,
      query: {
        'limit': '50',
        'read': '$read',
        if (cursor != null) 'cursor': cursor,
      },
    );
    if (older || !_reservationMessageCursors.containsKey(ticketId)) {
      _reservationMessageCursors[ticketId] = raw['next'] as String?;
    }
    return (raw['items'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (j) => ReservationMessage(
            id: j['id'] as String,
            senderId: j['senderId'] as String,
            mine: j['mine'] as bool?,
            read: j['read'] == true,
            text: j['text'] as String,
            mediaId: j['mediaId'] as String?,
          ),
        )
        .toList();
  }

  bool hasMoreReservationMessages(String ticketId) =>
      _reservationMessageCursors[ticketId] != null;

  @override
  Future<void> sendReservationMessage(
    String ticketId, {
    String? text,
    String? mediaId,
  }) async {
    await _client.post(
      '/v1/events/reservations/$ticketId/messages',
      auth: true,
      body: {
        if (text != null) 'text': text,
        if (mediaId != null) 'mediaId': mediaId,
      },
    );
  }

  @override
  Future<void> confirmPayment(String eventId, String ticketId) async {
    await _client.post(
      '/v1/events/events/$eventId/attendees/$ticketId/confirm-payment',
      auth: true,
    );
  }

  @override
  Future<void> reviewEvent(String ticketId, String text) async {
    await _client.post(
      '/v1/events/reservations/$ticketId/review',
      auth: true,
      body: {'text': text},
    );
    await refreshAuthed();
  }

  @override
  Future<void> reportHost(String eventId, String reason) async {
    await _client.post(
      '/v1/events/events/$eventId/report-host',
      auth: true,
      body: {'reason': reason},
    );
  }

  @override
  Future<void> resolveHostReport(
    String id,
    HostReportAction action, {
    String? note,
  }) async {
    await _client.post(
      '/v1/events/ops/reports/$id/resolve',
      auth: true,
      body: {'action': action.name, if (note != null) 'note': note},
    );
  }

  Future<MaekelEvent> fetchEvent(String id) async {
    final raw = await _client.get(
      '/v1/events/events/$id',
      auth: true,
    ) as Map<String, dynamic>;
    final event = _parseEvent(raw);
    _events[id] = event;
    _notify();
    return event;
  }

  MaekelEvent _parseEvent(Map<String, dynamic> j) {
    return MaekelEvent(
      id: j['id'] as String,
      organizerId: j['organizerId'] as String,
      organizerName: (j['organizerName'] as String?) ?? '',
      organizerPhone: (j['organizerPhone'] as String?) ?? '',
      categoryId: j['categoryId'] as String,
      categoryName: (j['categoryName'] as String?) ?? '',
      title: j['title'] as String,
      description: (j['description'] as String?) ?? '',
      venueName: j['venueName'] as String,
      venueAddress: (j['venueAddress'] as String?) ?? '',
      subcity: j['subcity'] as String,
      startsAt: parseDt(j['startsAt']) ?? DateTime.now(),
      endsAt: parseDt(j['endsAt']),
      capacity: (j['capacity'] as num).toInt(),
      ticketsSold: (j['ticketsSold'] as num?)?.toInt() ?? 0,
      priceEtb: (j['priceEtb'] as num?)?.toInt() ?? 0,
      paymentMode: parsePaymentMode(j['paymentMode'] as String? ?? 'free'),
      status: parseEventStatus(j['status'] as String? ?? 'pending'),
      coverUrl: j['coverUrl'] as String?,
      imageUrls: ((j['imageUrls'] as List?) ?? const [])
          .map((e) => '$e')
          .where((e) => e.isNotEmpty)
          .toList(),
      licenceIds: ((j['licenceIds'] as List?) ?? const []).cast<String>(),
      checkInCode: j['checkInCode'] as String?,
      rejectionReason: j['rejectionReason'] as String?,
      createdAt: parseDt(j['createdAt']),
      updatedAt: parseDt(j['updatedAt']),
    );
  }

  EventHostReport _parseHostReport(Map<String, dynamic> j) => EventHostReport(
    id: j['id'] as String,
    eventId: j['eventId'] as String,
    eventTitle: j['eventTitle'] as String,
    organizerName: j['organizerName'] as String,
    reason: j['reason'] as String,
  );

  EventTicket _parseTicket(Map<String, dynamic> j) {
    return EventTicket(
      id: j['id'] as String,
      eventId: j['eventId'] as String,
      userId: j['userId'] as String,
      qty: (j['qty'] as num?)?.toInt() ?? 1,
      status: parseTicketStatus(j['status'] as String? ?? 'reserved'),
      ticketCode: j['ticketCode'] as String,
      guestCodes: List<String>.from(j['guestCodes'] ?? const []),
      admitted: List<String>.from(j['admitted'] ?? const []),
      unread: j['unread'] as int? ?? 0,
      review: j['review'] as String?,
      createdAt: parseDt(j['createdAt']) ?? DateTime.now(),
      eventTitle: j['eventTitle'] as String?,
      venueName: j['venueName'] as String?,
      subcity: j['subcity'] as String?,
      startsAt: parseDt(j['startsAt']),
      eventStatus: j['eventStatus'] != null
          ? parseEventStatus(j['eventStatus'] as String)
          : null,
      priceEtb: (j['priceEtb'] as num?)?.toInt(),
      paymentMode: j['paymentMode'] != null
          ? parsePaymentMode(j['paymentMode'] as String)
          : null,
    );
  }
}
