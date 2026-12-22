import 'dart:async';

import '../services/api_market_repository.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../../../app/theme.dart';
import '../../../core/widgets/glass_panel.dart';
import '../components/market_shell.dart';
import '../providers/market_providers.dart';
import '../../../l10n/app_localizations.dart';

class MarketMessagesScreen extends ConsumerStatefulWidget {
  const MarketMessagesScreen({super.key, this.adId});

  final String? adId;

  @override
  ConsumerState<MarketMessagesScreen> createState() => _InboxState();
}

class _InboxState extends ConsumerState<MarketMessagesScreen> {
  Timer? _timer;
  bool _loading = false;
  Future<void> _refresh() async {
    if (!mounted || _loading || ModalRoute.of(context)?.isCurrent != true)
      return;
    final repo = ref.read(marketRepositoryProvider);
    if (repo is! ApiMarketRepository) return;
    _loading = true;
    try {
      await repo.refreshInbox();
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final adId = widget.adId;
    final threads = ref
        .watch(marketThreadsProvider)
        .where((thread) => adId == null || thread.adId == adId)
        .toList();
    final userId = ref.watch(marketUserIdProvider);
    final repo = ref.watch(marketRepositoryProvider);
    final l10n = AppLocalizations.of(context)!;

    return MarketShell(
      title: adId == null
          ? l10n.marketMessages
          : repo.getAd(adId)?.title ?? l10n.marketListingMessages,
      child: threads.isEmpty
          ? Center(child: Text(AppLocalizations.of(context)!.marketNoChats))
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount:
                  threads.length +
                  (repo is ApiMarketRepository && repo.hasMoreThreads ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                if (index == threads.length) {
                  final api = repo as ApiMarketRepository;
                  return Center(
                    child: TextButton(
                      onPressed: api.loadMoreThreads,
                      child: const Text('Load more'),
                    ),
                  );
                }
                final thread = threads[index];
                final ad = repo.getAd(thread.adId);
                final otherId = userId == thread.sellerId
                    ? thread.buyerId
                    : thread.sellerId;
                final otherName = repo.getSeller(otherId)?.name;
                final participant = thread.participantLabel(
                  l10n,
                  userId,
                  otherName,
                );

                return InkWell(
                  onTap: () =>
                      context.push('${AppRoutes.marketMessages}/${thread.id}'),
                  borderRadius: BorderRadius.circular(18),
                  child: GlassPanel(
                    borderRadius: 18,
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            color: MaekelColors.panelLift,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ad == null || ad.photoUrls.isEmpty
                              ? const Icon(Icons.chat_bubble_outline)
                              : Image.network(
                                  ad.photoUrls.first,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.chat_bubble_outline),
                                ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                ad?.title ??
                                    '${l10n.marketListing} ${thread.adId.split('-').first.toUpperCase()}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                participant,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                thread.lastMessage ?? l10n.marketStartChatting,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                        if (thread.unread > 0)
                          Badge(label: Text(thread.unread.toString())),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: MaekelColors.muted,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
