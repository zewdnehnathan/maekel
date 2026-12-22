import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/events_shell.dart';
import '../providers/events_providers.dart';
import '../services/api_events_repository.dart';
import 'reservation_chat_screen.dart';

class EventsChatsScreen extends ConsumerStatefulWidget {
  const EventsChatsScreen({super.key});

  @override
  ConsumerState<EventsChatsScreen> createState() => _EventsChatsScreenState();
}

class _EventsChatsScreenState extends ConsumerState<EventsChatsScreen> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(eventsRepositoryProvider).refreshAuthed());
    });
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted)
        unawaited(ref.read(eventsRepositoryProvider).refreshAuthed());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(eventsChangeTickProvider);
    final repository = ref.watch(eventsRepositoryProvider);
    final chats = repository.getEventChats();
    final hasMore =
        repository is ApiEventsRepository && repository.hasMoreEventChats;
    return EventsShell(
      title: 'Event chats',
      child: RefreshIndicator(
        onRefresh: () => ref.read(eventsRepositoryProvider).refreshAuthed(),
        child: chats.isEmpty
            ? ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Your event conversations will appear here.',
                      style: const TextStyle(color: MaekelColors.muted),
                    ),
                  ),
                ],
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                itemCount: chats.length + (hasMore ? 1 : 0),
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  if (index == chats.length) {
                    final api = repository as ApiEventsRepository;
                    return Center(
                      child: TextButton(
                        onPressed: api.loadMoreEventChats,
                        child: const Text('Load more'),
                      ),
                    );
                  }
                  final chat = chats[index];
                  return GlassPanel(
                    child: ListTile(
                      leading: Badge(
                        isLabelVisible: chat.unread > 0,
                        label: Text(chat.unread.toString()),
                        child: const CircleAvatar(
                          backgroundColor: MaekelColors.events,
                          child: Icon(Icons.chat_bubble_outline),
                        ),
                      ),
                      title: Text(chat.participantName),
                      subtitle: Text(chat.eventTitle),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => openReservationChat(
                        context,
                        chat.ticketId,
                        isHost: chat.isHost,
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}
