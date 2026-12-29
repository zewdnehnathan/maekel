import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maekel/core/network/api_client.dart';
import 'package:maekel/core/network/token_store.dart';
import 'package:maekel/features/food/services/api_food_repository.dart';

Map<String, Object?> order(String id, {String? riderId}) => {
  'id': id,
  'customerId': 'customer',
  'merchantId': 'merchant',
  'lines': [],
  'address': {
    'label': 'Home',
    'subcity': 'Bole',
    'details': 'Gate 4, blue building',
  },
  'notes': 'Call at the gate',
  'subtotalEtb': 200,
  'deliveryFeeEtb': 70,
  'status': 'ready',
  'deliveryOtp': '1234',
  'createdAt': '2026-12-29T10:00:00Z',
  'riderId': riderId,
  'customerPhone': riderId == null ? null : '+251911111111',
  'pickupMerchant': {
    'id': 'merchant',
    'name': 'Pickup restaurant',
    'kind': 'restaurant',
    'subcity': 'CMC',
    'isOpen': true,
    'etaMinutes': 35,
    'deliveryFeeEtb': 70,
    'minOrderEtb': 150,
    'rating': 4.0,
    'coverUrl': '',
    'hoursLabel': '10:00 - 22:00',
    'ownerPhone': '+251922222222',
  },
};

void main() {
  test(
    'refresh removes jobs claimed by this rider and by other riders',
    () async {
      var claimed = false;
      final repo = ApiFoodRepository(
        ApiClient(
          tokenStore: TokenStore()..setAccessToken('test-token'),
          httpClient: MockClient((request) async {
            Object body = {'items': []};
            if (request.url.path.endsWith('/jobs')) {
              body = {
                'available': claimed ? [] : [order('mine'), order('other')],
                'active': claimed ? [order('mine', riderId: 'rider')] : [],
                'next': null,
              };
            } else if (request.url.path.endsWith('/claim')) {
              claimed = true;
              body = order('mine', riderId: 'rider');
            }
            return http.Response(jsonEncode(body), 200);
          }),
        ),
      );
      addTearDown(repo.dispose);
      expect((await repo.getRiderJobs()).available, hasLength(2));
      await repo.riderClaim('mine');
      final refreshed = await repo.getRiderJobs();
      expect(refreshed.available, isEmpty);
      expect(refreshed.active.single.id, 'mine');
      expect(refreshed.active.single.customerPhone, '+251911111111');
      expect(refreshed.active.single.address.details, 'Gate 4, blue building');
      expect(refreshed.active.single.notes, 'Call at the gate');
      expect(refreshed.active.single.pickupMerchant?.name, 'Pickup restaurant');
      expect(refreshed.active.single.pickupMerchant?.subcity, 'CMC');
    },
  );

  test(
    'refresh revalidates loaded pages and updates the pagination cursor',
    () async {
      var changed = false;
      final repo = ApiFoodRepository(
        ApiClient(
          tokenStore: TokenStore()..setAccessToken('test-token'),
          httpClient: MockClient((request) async {
            Object body = {'items': []};
            if (request.url.path.endsWith('/jobs')) {
              final second = request.url.queryParameters['cursor'] != null;
              body = {
                'available': changed
                    ? [order('remaining')]
                    : [order(second ? 'page2' : 'page1')],
                'active': [],
                'next': changed || second ? null : 'page2-cursor',
              };
            }
            return http.Response(jsonEncode(body), 200);
          }),
        ),
      );
      addTearDown(repo.dispose);
      await repo.getRiderJobs();
      expect((await repo.loadMoreRiderJobs()).available, hasLength(2));
      changed = true;
      final jobs = await repo.getRiderJobs();
      expect(jobs.available.map((job) => job.id), ['remaining']);
      expect(repo.hasMoreRiderJobs, isFalse);
    },
  );
}
