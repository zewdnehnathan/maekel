import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:maekel/features/events/models/events_models.dart';
import 'package:maekel/features/events/providers/events_providers.dart';
import 'package:maekel/features/events/screens/reservation_chat_screen.dart';
import 'package:maekel/features/events/services/events_repository.dart';
import 'package:maekel/l10n/app_localizations.dart';

void main() {
  for (final host in [true, false]) {
    testWidgets('reservation messages keep their side for host=$host', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(430, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _Messages(host);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, state) =>
                ReservationChatScreen(ticketId: 'ticket', isHost: host),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            eventsRepositoryProvider.overrideWithValue(repository),
            eventsUserIdProvider.overrideWithValue(host ? 'host' : 'guest'),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
          ),
        ),
      );
      await tester.pump();
      final first = find.ancestor(
        of: find.text(_Messages.opening),
        matching: find.byType(Card),
      );
      final reply = find.ancestor(
        of: find.text('Please send the screenshot'),
        matching: find.byType(Card),
      );
      expect(tester.getSize(first).width, lessThan(430 * .75));
      expect(
        tester.getCenter(first).dx,
        host ? lessThan(215) : greaterThan(215),
      );
      expect(
        tester.getCenter(reply).dx,
        host ? greaterThan(215) : lessThan(215),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _Messages implements EventsRepository {
  _Messages(this.host);
  final bool host;
  @override
  List<EventChatThread> getEventChats() => const [];
  static const opening =
      'I just reserved three places. Should I transfer the payment to the account you provided?';
  @override
  Future<List<ReservationMessage>> getReservationMessages(
    String ticketId, {
    bool read = false,
    bool older = false,
  }) async => [
    ReservationMessage(id: '1', senderId: 'guest', text: opening, mine: !host),
    ReservationMessage(
      id: '2',
      senderId: 'host',
      text: 'Please send the screenshot',
      mine: host,
    ),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
