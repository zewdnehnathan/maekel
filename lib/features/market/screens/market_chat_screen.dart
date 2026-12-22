import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme.dart';
import '../components/market_safety_banner.dart';
import '../components/market_shell.dart';
import '../models/market_models.dart';
import '../providers/market_providers.dart';
import '../services/api_market_repository.dart';
import '../../../l10n/app_localizations.dart';

class MarketChatScreen extends ConsumerStatefulWidget {
  const MarketChatScreen({super.key, required this.threadId});

  final String threadId;

  @override
  ConsumerState<MarketChatScreen> createState() => _MarketChatScreenState();
}

class _MarketChatScreenState extends ConsumerState<MarketChatScreen> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _poll;
  int _lastMessageCount = 0;
  bool _sending = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _reloadMessages(scrollToEnd: true);
      if (!mounted) return;
      _poll = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(_reloadMessages());
      });
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reloadMessages({
    bool scrollToEnd = false,
    bool older = false,
  }) async {
    final repo = ref.read(marketRepositoryProvider);
    if (repo is! ApiMarketRepository) return;
    try {
      await repo.loadMessages(
        widget.threadId,
        older: older,
        read:
            ModalRoute.of(context)?.isCurrent == true &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      );
      if (mounted && _loadError != null) setState(() => _loadError = null);
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
      return;
    }
    if (!mounted) return;
    final count = ref
        .read(marketRepositoryProvider)
        .getMessages(widget.threadId)
        .length;
    final shouldScroll = !older && (scrollToEnd || count > _lastMessageCount);
    _lastMessageCount = count;
    if (shouldScroll) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent + 80,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    }
  }

  Future<void> _send() async {
    final userId = ref.read(marketUserIdProvider);
    final text = _controller.text.trim();
    if (userId == null || text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await ref
          .read(marketRepositoryProvider)
          .sendMessage(threadId: widget.threadId, senderId: userId, body: text);
      if (!mounted) return;
      if (_controller.text.trim() == text) _controller.clear();
      await _reloadMessages(scrollToEnd: true);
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
    final messages = ref.watch(marketMessagesProvider(widget.threadId));
    final threads = ref.watch(marketThreadsProvider);
    final userId = ref.watch(marketUserIdProvider);
    final repo = ref.watch(marketRepositoryProvider);

    ChatThread? t;
    for (final thread in threads) {
      if (thread.id == widget.threadId) {
        t = thread;
        break;
      }
    }
    final ad = t == null ? null : repo.getAd(t.adId);
    final otherId = t == null
        ? null
        : (t.buyerId == userId ? t.sellerId : t.buyerId);
    final other = otherId == null ? null : repo.getSeller(otherId);

    final l10n = AppLocalizations.of(context)!;
    final participant = t?.participantLabel(l10n, userId, other?.name);
    final title =
        ad?.title ??
        (t == null
            ? l10n.marketChatTitle
            : '${l10n.marketListing} ${t.adId.split('-').first.toUpperCase()}');

    return MarketShell(
      title: title,
      showBottomNav: false,
      actions: [
        // Call only when seller opted into Show phone — goes through reveal limits.
        if (t != null && t.buyerId == userId && other?.showPhone == true)
          IconButton(
            onPressed: () async {
              try {
                final phone = await ref
                    .read(marketRepositoryProvider)
                    .revealPhone(t!.adId);
                await launchUrl(Uri(scheme: 'tel', path: phone));
              } catch (e) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text('$e')));
              }
            },
            icon: const Icon(Icons.call_rounded),
            color: MaekelColors.signal,
          ),
      ],
      child: Column(
        children: [
          if (participant != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                participant,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          if (_loadError != null) Text(_loadError!),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: MarketSafetyBanner(compact: true),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              itemCount:
                  messages.length +
                  (repo is ApiMarketRepository &&
                          repo.hasMoreMessages(widget.threadId)
                      ? 1
                      : 0),
              itemBuilder: (context, index) {
                if (index == 0 &&
                    repo is ApiMarketRepository &&
                    repo.hasMoreMessages(widget.threadId)) {
                  return Center(
                    child: TextButton(
                      onPressed: () => _reloadMessages(older: true),
                      child: const Text('Load older messages'),
                    ),
                  );
                }
                final hasMore =
                    repo is ApiMarketRepository &&
                    repo.hasMoreMessages(widget.threadId);
                final msg = messages[index - (hasMore ? 1 : 0)];
                final isMine = msg.senderId == userId;
                final isSystem = msg.senderId == 'system';
                final align = isSystem
                    ? Alignment.center
                    : (isMine ? Alignment.centerRight : Alignment.centerLeft);
                final bg = isSystem
                    ? MaekelColors.panelLift
                    : (isMine
                          ? MaekelColors.signal.withValues(alpha: 0.2)
                          : MaekelColors.panel);
                return Align(
                  alignment: align,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * 0.78,
                    ),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: MaekelColors.glassBorder),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          msg.body,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(
                                fontSize: 14,
                                color: isSystem
                                    ? MaekelColors.muted
                                    : MaekelColors.ink,
                              ),
                        ),
                        if (isMine)
                          Icon(
                            msg.read ? Icons.done_all : Icons.done,
                            size: 14,
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      style: const TextStyle(color: MaekelColors.ink),
                      decoration: InputDecoration(
                        hintText: l10n.marketMessageHint,
                      ),
                      onSubmitted: t == null ? null : (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending || t == null ? null : _send,
                    style: IconButton.styleFrom(
                      backgroundColor: MaekelColors.signal,
                      foregroundColor: MaekelColors.voidBlack,
                    ),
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
