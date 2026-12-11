import 'package:flutter_test/flutter_test.dart';
import 'package:maekel/features/market/models/market_models.dart';
import 'package:maekel/features/market/services/market_repository.dart';

void main() {
  test(
    'public listings rank by seller rating unless another sort is selected',
    () async {
      final repo = InMemoryMarketRepository();

      Future<void> publish(String sellerId, int price) async {
        final ad = await repo.createAd(
          sellerId: sellerId,
          categoryId: 'phones',
          title: 'Phone from $sellerId',
          description: 'Unlocked and in working condition',
          priceEtb: price,
          condition: AdCondition.used,
          subcity: 'Bole',
          photoUrls: ['https://example.com/phone.jpg'],
        );
        await repo.updateAdStatus(ad.id, status: AdStatus.approved);
      }

      await publish('first', 100);
      await publish('second', 300);
      await publish('unrated', 200);
      await repo.rateSeller('first', 'buyer', 5);
      await repo.rateSeller('second', 'buyer', 1);

      Iterable<String> sellers(MarketFilters filters) =>
          repo.searchAds(filters).map((ad) => ad.sellerId);

      expect(sellers(const MarketFilters()), ['first', 'second', 'unrated']);
      expect(sellers(const MarketFilters(sort: AdSort.newest)), [
        'unrated',
        'second',
        'first',
      ]);
      expect(sellers(const MarketFilters(sort: AdSort.priceLow)), [
        'first',
        'unrated',
        'second',
      ]);
      expect(sellers(const MarketFilters(sort: AdSort.priceHigh)), [
        'second',
        'unrated',
        'first',
      ]);
      expect(sellers(const MarketFilters(maxPrice: 200)), ['first', 'unrated']);

      await repo.rateSeller('second', 'buyer', 5);
      expect(sellers(const MarketFilters()), ['second', 'first', 'unrated']);
    },
  );
}
