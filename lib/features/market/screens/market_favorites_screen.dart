import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/router.dart';
import '../components/ad_card.dart';
import '../components/market_shell.dart';
import '../providers/market_providers.dart';
import '../services/api_market_repository.dart';
import '../../../l10n/app_localizations.dart';

class MarketFavoritesScreen extends ConsumerWidget {
  const MarketFavoritesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ads = ref.watch(favoriteAdsProvider);
    final favorites = ref.watch(favoriteIdsProvider);
    final userId = ref.watch(marketUserIdProvider);

    return MarketShell(
      title: AppLocalizations.of(context)!.marketFavoritesTitle,
      child: ads.isEmpty
          ? Center(child: Text(AppLocalizations.of(context)!.marketNoFavorites))
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount:
                  ads.length +
                  (ref.watch(marketRepositoryProvider) is ApiMarketRepository &&
                          (ref.watch(
                            marketRepositoryProvider,
                          ) as ApiMarketRepository).hasMoreFavorites
                      ? 1
                      : 0),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.68,
              ),
              itemBuilder: (context, index) {
                if (index == ads.length) {
                  final api =
                      ref.read(marketRepositoryProvider) as ApiMarketRepository;
                  return Center(
                    child: TextButton(
                      onPressed: api.loadMoreFavorites,
                      child: const Text('Load more'),
                    ),
                  );
                }
                final ad = ads[index];
                return AdCard(
                  ad: ad,
                  isFavorite: favorites.contains(ad.id),
                  onTap: () => context.push('${AppRoutes.market}/ads/${ad.id}'),
                  onFavoriteTap: userId == null
                      ? null
                      : () {
                          ref
                              .read(marketRepositoryProvider)
                              .toggleFavorite(userId, ad.id);
                        },
                );
              },
            ),
    );
  }
}
