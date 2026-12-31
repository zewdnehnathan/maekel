import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/admin/screens/admin_staff_screen.dart';
import '../features/auth/providers/auth_provider.dart';
import '../features/auth/screens/otp_screen.dart';
import '../features/auth/screens/phone_screen.dart';
import '../features/auth/screens/signup_email_screen.dart';
import '../features/events/screens/event_detail_screen.dart';
import '../features/events/screens/reservation_chat_screen.dart';
import '../features/events/screens/events_create_screen.dart';
import '../features/events/screens/events_chats_screen.dart';
import '../features/events/screens/events_my_screen.dart';
import '../features/events/screens/events_ops_screen.dart';
import '../features/events/screens/events_screen.dart';
import '../features/events/screens/events_tickets_screen.dart';
import '../features/food/screens/food_apply_screen.dart';
import '../features/food/screens/food_cart_screen.dart';
import '../features/food/screens/food_checkout_screen.dart';
import '../features/food/screens/food_delivery_console_screen.dart';
import '../features/food/screens/food_merchant_console_screen.dart';
import '../features/food/screens/food_merchant_screen.dart';
import '../features/food/screens/food_ops_screen.dart';
import '../features/food/screens/food_order_detail_screen.dart';
import '../features/food/screens/food_orders_screen.dart';
import '../features/food/screens/food_reports_screen.dart';
import '../features/food/screens/food_rider_screen.dart';
import '../features/food/screens/food_screen.dart';
import '../features/games/models/board_game_match.dart';
import '../features/games/screens/board_game_screen.dart';
import '../features/games/screens/brick_breaker_screen.dart';
import '../features/games/screens/candy_crush_screen.dart';
import '../features/games/screens/games_hub_screen.dart';
import '../features/games/screens/road_fighter_screen.dart';
import '../features/games/screens/tetris_screen.dart';
import '../features/home/screens/home_screen.dart';
import '../features/market/screens/market_ad_detail_screen.dart';
import '../features/market/screens/market_category_screen.dart';
import '../features/market/screens/market_chat_screen.dart';
import '../features/market/screens/market_favorites_screen.dart';
import '../features/market/screens/market_messages_screen.dart';
import '../features/market/screens/market_my_ads_screen.dart';
import '../features/market/screens/market_ops_screen.dart';
import '../features/market/screens/market_screen.dart';
import '../features/market/screens/market_sell_screen.dart';
import '../features/ride/screens/ride_driver_screen.dart';
import '../features/ride/screens/ride_history_screen.dart';
import '../features/ride/screens/ride_ops_screen.dart';
import '../features/ride/screens/ride_screen.dart';
import '../features/ride/screens/ride_trip_screen.dart';

abstract final class AppRoutes {
  static const auth = '/auth';
  static const otp = '/auth/otp';
  static const signupEmail = '/auth/signup-email';
  static const home = '/home';

  static const ride = '/ride';
  static const rideDriver = '/ride/driver';
  static const rideHistory = '/ride/history';
  static const rideOps = '/ride/ops';
  static const rideTrips = '/ride/trips';
  static const rideRequest = '/ride/request';

  static const market = '/market';
  static const marketSell = '/market/sell';
  static const marketMyAds = '/market/my-ads';
  static const marketFavorites = '/market/favorites';
  static const marketMessages = '/market/messages';
  static const marketOps = '/market/ops';
  static const adminStaff = '/admin/staff';

  static const food = '/food';
  static const foodCart = '/food/cart';
  static const foodCheckout = '/food/checkout';
  static const foodOrders = '/food/orders';
  static const foodMerchantConsole = '/food/console';
  static const foodRider = '/food/rider';
  static const foodOps = '/food/ops';
  static const foodApply = '/food/apply';
  static const foodDeliveryConsole = '/food/delivery';
  static const foodReports = '/food/reports';

  static const games = '/games';
  static const brickBreaker = '/games/brick-breaker';
  static const tetris = '/games/tetris';
  static const candyCrush = '/games/candy-crush';
  static const roadFighter = '/games/road-fighter';
  static const checkers = '/games/checkers';
  static const chess = '/games/chess';

  static const events = '/events';
  static const eventsChats = '/events/chats';
  static const eventsMine = '/events/mine';
  static const eventsTickets = '/events/tickets';
  static const eventsCreate = '/events/create';
  static const eventsOps = '/events/ops';
}

final _rootNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((ref) {
  final authRefresh = _AuthRefresh(ref);

  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: AppRoutes.home,
    refreshListenable: authRefresh,
    redirect: (context, state) {
      final auth = ref.read(authProvider);
      final isAuthed = auth.isAuthenticated;
      final loc = state.matchedLocation;
      final onAuthFlow = loc == AppRoutes.auth || loc == AppRoutes.otp;

      if (!isAuthed && !onAuthFlow) {
        return AppRoutes.auth;
      }
      if (auth.signupEmailPending) {
        return loc == AppRoutes.signupEmail ? null : AppRoutes.signupEmail;
      }
      if (isAuthed && (onAuthFlow || loc == AppRoutes.signupEmail)) {
        return AppRoutes.home;
      }
      if (!isAuthed &&
          loc == AppRoutes.otp &&
          auth.pendingPhoneE164 == null) {
        return AppRoutes.auth;
      }
      final session = auth.session;
      if (loc == AppRoutes.marketOps &&
          session != null &&
          !session.isMarketModerator) {
        return AppRoutes.marketMyAds;
      }
      if (loc == AppRoutes.adminStaff &&
          session != null &&
          !session.isPlatformAdmin) {
        return AppRoutes.home;
      }
      if (loc == AppRoutes.foodOps &&
          session != null &&
          !session.isFoodOps) {
        return AppRoutes.food;
      }
      if (loc == AppRoutes.foodMerchantConsole &&
          session != null &&
          !session.isFoodMerchant &&
          !session.isFoodOps) {
        return AppRoutes.food;
      }
      if (loc == AppRoutes.foodRider &&
          session != null &&
          !session.isFoodRider) {
        return AppRoutes.food;
      }
      if (loc == AppRoutes.foodDeliveryConsole &&
          session != null &&
          !session.isFoodDeliveryMerchant &&
          !session.isFoodOps) {
        return AppRoutes.food;
      }
      if (loc == AppRoutes.rideOps &&
          session != null &&
          !session.isRideOps) {
        return AppRoutes.ride;
      }
      if (loc == AppRoutes.eventsOps &&
          session != null &&
          !session.isEventsOps) {
        return AppRoutes.events;
      }
      return null;
    },
    routes: [
      GoRoute(
        path: AppRoutes.auth,
        builder: (context, state) => const PhoneScreen(),
      ),
      GoRoute(
        path: AppRoutes.otp,
        builder: (context, state) => const OtpScreen(),
      ),
      GoRoute(
        path: AppRoutes.signupEmail,
        builder: (context, state) => const SignupEmailScreen(),
      ),
      GoRoute(
        path: AppRoutes.home,
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: AppRoutes.adminStaff,
        builder: (context, state) => const AdminStaffScreen(),
      ),
      GoRoute(
        path: AppRoutes.ride,
        builder: (context, state) => const RideScreen(),
        routes: [
          GoRoute(
            path: 'driver',
            builder: (context, state) => const RideDriverScreen(),
          ),
          GoRoute(
            path: 'history',
            builder: (context, state) => const RideHistoryScreen(),
          ),
          GoRoute(
            path: 'ops',
            builder: (context, state) => const RideOpsScreen(),
          ),
          GoRoute(
            path: 'request',
            builder: (context, state) => const RideScreen(),
          ),
          GoRoute(
            path: 'trips/:id',
            builder: (context, state) => RideTripScreen(
              tripId: state.pathParameters['id']!,
            ),
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.market,
        builder: (context, state) => const MarketScreen(),
        routes: [
          GoRoute(
            path: 'sell',
            builder: (context, state) => MarketSellScreen(
              editAdId: state.uri.queryParameters['edit'],
            ),
          ),
          GoRoute(
            path: 'my-ads',
            builder: (context, state) => const MarketMyAdsScreen(),
          ),
          GoRoute(
            path: 'ops',
            builder: (context, state) => const MarketOpsScreen(),
          ),
          GoRoute(
            path: 'favorites',
            builder: (context, state) => const MarketFavoritesScreen(),
          ),
          GoRoute(
            path: 'messages',
            builder: (context, state) =>
                MarketMessagesScreen(adId: state.uri.queryParameters['ad']),
            routes: [
              GoRoute(
                path: ':threadId',
                builder: (context, state) => MarketChatScreen(
                  threadId: state.pathParameters['threadId']!,
                ),
              ),
            ],
          ),
          GoRoute(
            path: 'c/:categoryId',
            builder: (context, state) => MarketCategoryScreen(
              categoryId: state.pathParameters['categoryId']!,
            ),
          ),
          GoRoute(
            path: 'ads/:adId',
            builder: (context, state) => MarketAdDetailScreen(
              adId: state.pathParameters['adId']!,
            ),
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.food,
        builder: (context, state) => const FoodScreen(),
        routes: [
          GoRoute(
            path: 'merchant/:id',
            builder: (context, state) => FoodMerchantScreen(
              merchantId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: 'cart',
            builder: (context, state) => const FoodCartScreen(),
          ),
          GoRoute(
            path: 'checkout',
            builder: (context, state) => const FoodCheckoutScreen(),
          ),
          GoRoute(
            path: 'console',
            builder: (context, state) => const FoodMerchantConsoleScreen(),
          ),
          GoRoute(
            path: 'apply',
            builder: (context, state) => const FoodApplyScreen(),
          ),
          GoRoute(
            path: 'delivery',
            builder: (context, state) => const FoodDeliveryConsoleScreen(),
          ),
          GoRoute(
            path: 'reports',
            builder: (context, state) => FoodReportsScreen(
              isDeliveryCompany:
                  state.uri.queryParameters['kind'] == 'delivery',
            ),
          ),
          GoRoute(
            path: 'rider',
            builder: (context, state) => const FoodRiderScreen(),
          ),
          GoRoute(
            path: 'ops',
            builder: (context, state) => const FoodOpsScreen(),
          ),
          GoRoute(
            path: 'orders',
            builder: (context, state) => const FoodOrdersScreen(),
            routes: [
              GoRoute(
                path: ':id',
                builder: (context, state) => FoodOrderDetailScreen(
                  orderId: state.pathParameters['id']!,
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.games,
        builder: (context, state) => const GamesHubScreen(),
        routes: [
          GoRoute(
            path: 'brick-breaker',
            builder: (context, state) => const BrickBreakerScreen(),
          ),
          GoRoute(
            path: 'tetris',
            builder: (context, state) => const TetrisScreen(),
          ),
          GoRoute(
            path: 'candy-crush',
            builder: (context, state) => const CandyCrushScreen(),
          ),
          GoRoute(
            path: 'road-fighter',
            builder: (context, state) => const RoadFighterScreen(),
          ),
          for (final game in BoardGame.values)
            GoRoute(
              path: game.name,
              builder: (context, state) => BoardGameScreen(game: game),
              routes: [
                GoRoute(
                  path: ':id',
                  builder: (context, state) {
                    final id = state.pathParameters['id']!;
                    return BoardGameScreen(
                      key: ValueKey(id),
                      game: game,
                      matchId: id,
                    );
                  },
                ),
              ],
            ),
        ],
      ),
      GoRoute(
        path: AppRoutes.events,
        builder: (context, state) => const EventsScreen(),
        routes: [
          GoRoute(
            path: 'mine',
            builder: (context, state) => const EventsMyScreen(),
          ),
          GoRoute(
            path: 'tickets',
            builder: (context, state) => const EventsTicketsScreen(),
          ),
          GoRoute(
            path: 'chats',
            builder: (context, state) => const EventsChatsScreen(),
          ),
          GoRoute(
            path: 'create',
            builder: (context, state) => EventsCreateScreen(
              editEventId: state.uri.queryParameters['edit'],
            ),
          ),
          GoRoute(
            path: 'ops',
            builder: (context, state) => const EventsOpsScreen(),
          ),
          GoRoute(
            path: 'reservations/:ticketId',
            builder: (context, state) => ReservationChatScreen(
              ticketId: state.pathParameters['ticketId']!,
              isHost: state.uri.queryParameters['host'] == 'true',
            ),
          ),
          GoRoute(
            path: ':id',
            builder: (context, state) => EventDetailScreen(
              eventId: state.pathParameters['id']!,
            ),
          ),
        ],
      ),
    ],
  );
});

class _AuthRefresh extends ChangeNotifier {
  _AuthRefresh(this._ref) {
    _ref.listen<AuthState>(authProvider, (_, _) => notifyListeners());
  }

  final Ref _ref;
}
