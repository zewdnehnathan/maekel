import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../../../l10n/app_localizations.dart';
import '../components/events_shell.dart';
import '../providers/events_providers.dart';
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
      if (mounted) unawaited(ref.read(eventsRepositoryProvider).refreshAuthed());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tickets = ref.watch(myEventTicketsProvider);
    final l10n = AppLocalizations.of(context)!;
    return EventsShell(
      title: 'Event chats',
      child: RefreshIndicator(
        onRefresh: () => ref.read(eventsRepositoryProvider).refreshAuthed(),
        child: tickets.isEmpty
            ? ListView(children: [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Your event conversations will appear here.',
                      style: const TextStyle(color: MaekelColors.muted)),
                ),
              ])
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                itemCount: tickets.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final ticket = tickets[index];
                  return GlassPanel(
                    child: ListTile(
                      leading: Badge(
                        isLabelVisible: ticket.unread > 0,
                        label: Text(ticket.unread.toString()),
                        child: const CircleAvatar(
                          backgroundColor: MaekelColors.events,
                          child: Icon(Icons.chat_bubble_outline),
                        ),
                      ),
                      title: Text(ticket.eventTitle ?? l10n.eventsTitle),
                      subtitle: Text(l10n.eventsChatHost),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => openReservationChat(
                        context,
                        ticket.id,
                        isHost: false,
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}
