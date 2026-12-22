import 'dart:typed_data';

import '../models/events_models.dart';

abstract class EventsRepository {
  Stream<void> get changes;
  void dispose();

  List<EventCategory> getCategories();
  List<String> getSubcities();
  List<MaekelEvent> getCatalog();
  List<MaekelEvent> getMyEvents();
  List<EventTicket> getMyTickets();
  List<EventChatThread> getEventChats();
  MaekelEvent? getEvent(String id);

  Future<void> refreshCatalog({EventFilters? filters});
  Future<void> refreshAuthed();
  void clearAuthed();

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
  });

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
  });

  Future<String> uploadPhoto({
    required List<int> bytes,
    required String filename,
    String contentType = 'image/jpeg',
  });

  Future<MaekelEvent> updateEventStatus(
    String id, {
    required EventStatus status,
    String? reason,
  });

  Future<EventTicket> rsvp(String eventId, {int qty = 1});
  Future<void> cancelRsvp(String eventId);

  Future<List<EventAttendee>> getAttendees(String eventId, {bool more = false});
  Future<String?> getCheckInCode(String eventId);
  Future<bool> checkIn(
    String eventId, {
    String? ticketCode,
    String? ticketId,
    required String doorId,
  });

  String? get hostWarning;
  bool get hostSuspended;

  Future<String> uploadScreenshot({
    required EventScreenshotPurpose purpose,
    required Uint8List bytes,
    required String filename,
    required String contentType,
  });
  Future<Uint8List> getScreenshot(String id);
  Future<List<ReservationMessage>> getReservationMessages(
    String ticketId, {
    bool read = false,
    bool older = false,
  });
  Future<void> sendReservationMessage(
    String ticketId, {
    String? text,
    String? mediaId,
  });
  Future<void> confirmPayment(String eventId, String ticketId);
  Future<void> reviewEvent(String ticketId, String text);
  Future<void> reportHost(String eventId, String reason);
  Future<void> resolveHostReport(
    String id,
    HostReportAction action, {
    String? note,
  });

  Future<EventsOpsQueue> getOpsQueue();
  Future<void> suspendOrganizer(String organizerId, {bool suspended = true});
}
