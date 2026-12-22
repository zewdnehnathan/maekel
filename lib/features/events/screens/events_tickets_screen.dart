import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/events_shell.dart';
import '../models/events_models.dart';
import '../providers/events_providers.dart';
import '../services/api_events_repository.dart';
import 'reservation_chat_screen.dart';
import '../../../core/locale/place_l10n.dart';
import '../../../l10n/app_localizations.dart';

class EventsTicketsScreen extends ConsumerStatefulWidget {
  const EventsTicketsScreen({super.key});

  @override
  ConsumerState<EventsTicketsScreen> createState() =>
      _EventsTicketsScreenState();
}

class _EventsTicketsScreenState extends ConsumerState<EventsTicketsScreen> {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(eventsRepositoryProvider).refreshAuthed());
    });
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted) {
        unawaited(ref.read(eventsRepositoryProvider).refreshAuthed());
      }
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
    final repo = ref.watch(eventsRepositoryProvider);

    return EventsShell(
      title: AppLocalizations.of(context)!.eventsTickets,
      child: RefreshIndicator(
        onRefresh: () => ref.read(eventsRepositoryProvider).refreshAuthed(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
          children: [
            if (tickets.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 40),
                child: Text(
                  AppLocalizations.of(context)!.eventsNoTickets,
                  style: const TextStyle(color: MaekelColors.muted),
                ),
              )
            else
              ...tickets.map(
                (t) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: InkWell(
                    onTap: () =>
                        context.push('${AppRoutes.events}/${t.eventId}'),
                    borderRadius: BorderRadius.circular(16),
                    child: GlassPanel(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.eventTitle ??
                                  AppLocalizations.of(context)!.eventsTitle,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            if (t.ticketCode.isNotEmpty)
                              Text(
                                t.ticketCode,
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(color: MaekelColors.events),
                              ),
                            const SizedBox(height: 6),
                            Text(
                              [
                                if (t.venueName != null) t.venueName!,
                                if (t.subcity != null)
                                  localizedPlace(
                                    AppLocalizations.of(context)!,
                                    t.subcity!,
                                  ),
                                if (t.eventStatus == EventStatus.cancelled)
                                  EventStatus.cancelled.localized(
                                    AppLocalizations.of(context)!,
                                  )
                                else ...[
                                  'qty ${t.qty}',
                                  t.status.localized(
                                    AppLocalizations.of(context)!,
                                  ),
                                ],
                              ].join(' · '),
                              style: const TextStyle(color: MaekelColors.muted),
                            ),
                            for (final code in t.guestCodes)
                              SelectableText(code),
                            if (t.admitted.isNotEmpty ||
                                t.status == TicketStatus.checkedIn)
                              TextButton(
                                child: Text(
                                  t.review ??
                                      AppLocalizations.of(context)!
                                          .eventsReviewEvent,
                                ),
                                onPressed: () async {
                                  String value = t.review ?? '';
                                  final review = await showDialog<String>(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      title: Text(
                                        AppLocalizations.of(context)!
                                            .eventsReviewEvent,
                                      ),
                                      content: TextFormField(
                                        initialValue: value,
                                        maxLength: 1000,
                                        onChanged: (text) => value = text,
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(ctx, value.trim()),
                                          child: Text(
                                            AppLocalizations.of(context)!.save,
                                          ),
                                        ),
                                        if (repo is ApiEventsRepository &&
                                            repo.hasMoreMyTickets)
                                          Center(
                                            child: TextButton(
                                              onPressed: repo.loadMoreMyTickets,
                                              child: const Text('Load more'),
                                            ),
                                          ),
                                      ],
                                    ),
                                  );
                                  if (!context.mounted ||
                                      review == null ||
                                      review.isEmpty)
                                    return;
                                  try {
                                    await ref
                                        .read(eventsRepositoryProvider)
                                        .reviewEvent(t.id, review);
                                  } catch (error) {
                                    if (context.mounted)
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                            SnackBar(content: Text('$error')),
                                          );
                                  }
                                },
                              ),
                            FilledButton.icon(
                              onPressed: () => openReservationChat(
                                context,
                                t.id,
                                isHost: false,
                              ),
                              icon: Badge(
                                isLabelVisible: t.unread > 0,
                                label: Text(t.unread.toString()),
                                child: const Icon(Icons.chat_outlined),
                              ),
                              label: Text(
                                AppLocalizations.of(context)!.eventsChatHost,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
