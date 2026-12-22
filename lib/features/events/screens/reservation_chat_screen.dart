import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../l10n/app_localizations.dart';
import '../components/event_dialogs.dart';
import '../components/events_shell.dart';
import '../models/events_models.dart';
import '../providers/events_providers.dart';
import '../services/api_events_repository.dart';

void openReservationChat(
  BuildContext context,
  String ticketId, {
  required bool isHost,
}) {
  context.push('${AppRoutes.events}/reservations/$ticketId?host=$isHost');
}

class ReservationChatScreen extends ConsumerStatefulWidget {
  const ReservationChatScreen({
    super.key,
    required this.ticketId,
    required this.isHost,
  });

  final String ticketId;
  final bool isHost;

  @override
  ConsumerState<ReservationChatScreen> createState() =>
      _ReservationChatScreenState();
}

class _ReservationChatScreenState extends ConsumerState<ReservationChatScreen> {
  final _text = TextEditingController();
  Timer? _poll;
  List<ReservationMessage>? _messages;
  bool _loading = false;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
    _poll = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_load()),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load({bool older = false}) async {
    if (_loading) return;
    _loading = true;
    try {
      final messages = await ref
          .read(eventsRepositoryProvider)
          .getReservationMessages(
            widget.ticketId,
            older: older,
            read:
                ModalRoute.of(context)?.isCurrent == true &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed,
          );
      if (mounted)
        setState(() {
          if (older) {
            _messages = [...messages, ...?_messages];
          } else if (_messages == null) {
            _messages = messages;
          } else {
            final refreshedIds = messages.map((message) => message.id).toSet();
            _messages = [
              ..._messages!.where(
                (message) => !refreshedIds.contains(message.id),
              ),
              ...messages,
            ];
          }
          _error = null;
        });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _loading = false;
    }
  }

  Future<void> _send({bool screenshot = false}) async {
    final text = _text.text.trim();
    if (_sending || (!screenshot && text.isEmpty)) return;
    setState(() => _sending = true);
    try {
      final repo = ref.read(eventsRepositoryProvider);
      String? mediaId;
      if (screenshot) {
        final file = await ImagePicker().pickImage(source: ImageSource.gallery);
        if (file == null || !mounted) return;
        mediaId = await repo.uploadScreenshot(
          purpose: EventScreenshotPurpose.payment,
          bytes: await file.readAsBytes(),
          filename: file.name,
          contentType: eventScreenshotContentType(file),
        );
      }
      await repo.sendReservationMessage(
        widget.ticketId,
        text: text,
        mediaId: mediaId,
      );
      if (!mounted) return;
      if (_text.text.trim() == text) _text.clear();
      await _load();
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final userId = ref.watch(eventsUserIdProvider);
    final messages = _messages;
    final repository = ref.watch(eventsRepositoryProvider);
    final hasMoreMessages =
        repository is ApiEventsRepository &&
        repository.hasMoreReservationMessages(widget.ticketId);
    return EventsShell(
      title: widget.isHost ? l10n.eventsChatAttendee : l10n.eventsChatHost,
      showBottomNav: false,
      child: Column(
        children: [
          if (_error != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
          Expanded(
            child: messages == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : null,
                  )
                : messages.isEmpty
                ? Center(child: Text(l10n.eventsNoReservationMessages))
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(16),
                    itemCount: messages.length + (hasMoreMessages ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == messages.length) {
                        return Center(
                          child: TextButton(
                            onPressed: () => _load(older: true),
                            child: const Text('Load older messages'),
                          ),
                        );
                      }
                      final message = messages[messages.length - index - 1];
                      final mine = message.mine ?? (message.senderId == userId);
                      return Align(
                        alignment: mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * .72,
                          ),
                          child: Card(
                            color: mine
                                ? Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (message.text.isNotEmpty)
                                    Text(message.text),
                                  if (mine)
                                    Icon(
                                      message.read
                                          ? Icons.done_all
                                          : Icons.done,
                                      size: 14,
                                    ),
                                  if (message.mediaId != null)
                                    TextButton.icon(
                                      onPressed: () => showEventScreenshot(
                                        context,
                                        ref,
                                        message.mediaId!,
                                      ),
                                      icon: const Icon(Icons.image_outlined),
                                      label: Text(
                                        l10n.eventsViewPaymentScreenshot,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  IconButton(
                    tooltip: l10n.eventsSendPaymentScreenshot,
                    onPressed: _sending || messages == null
                        ? null
                        : () => _send(screenshot: true),
                    icon: const Icon(Icons.attach_file),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      maxLength: 2000,
                      decoration: InputDecoration(
                        hintText: l10n.marketMessageHint,
                        counterText: '',
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  IconButton(
                    onPressed: _sending || messages == null ? null : _send,
                    tooltip: l10n.eventsSendMessage,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
