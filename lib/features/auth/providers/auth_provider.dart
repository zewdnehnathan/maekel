import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/locale/auth_l10n.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_providers.dart';
import '../../../core/network/token_store.dart';
import '../../events/services/api_events_repository.dart';
import '../../food/services/api_food_repository.dart';
import '../../market/services/api_market_repository.dart';
import '../../ride/services/api_ride_repository.dart';

class AuthSession {
  const AuthSession({
    required this.userId,
    required this.phoneE164,
    required this.accessToken,
    this.roles = const [],
    this.accountStatus = 'active',
    this.warnMessage,
  });

  final String userId;
  final String phoneE164;
  final String accessToken;
  final List<String> roles;
  final String accountStatus;
  final String? warnMessage;

  bool get isWarned => accountStatus == 'warned';

  bool get isPlatformAdmin => roles.contains('platform_admin');

  bool get isMarketModerator =>
      isPlatformAdmin ||
      roles.contains('market_moderator') ||
      roles.contains('market_ops');

  bool get isFoodOps => isPlatformAdmin || roles.contains('food_ops');

  /// Assigned restaurant staff (not Food ops — ops uses Food ops screen).
  bool get isFoodMerchant => isPlatformAdmin || roles.contains('food_merchant');

  bool get isFoodDeliveryMerchant =>
      isPlatformAdmin || roles.contains('food_delivery_merchant');

  bool get isFoodRider =>
      isPlatformAdmin || isFoodOps || roles.contains('food_rider');

  bool get isRideOps => isPlatformAdmin || roles.contains('ride_ops');

  bool get isEventsOps => isPlatformAdmin || roles.contains('events_ops');
}

class AuthState {
  const AuthState({
    this.session,
    this.pendingPhoneE164,
    this.qaAccessRequired = false,
    this.signupEmailPending = false,
    this.isSubmitting = false,
    this.errorMessage,
  });

  final AuthSession? session;
  final String? pendingPhoneE164;
  final bool qaAccessRequired;
  final bool signupEmailPending;
  final bool isSubmitting;
  final String? errorMessage;

  bool get isAuthenticated => session != null;

  AuthState copyWith({
    AuthSession? session,
    String? pendingPhoneE164,
    bool? qaAccessRequired,
    bool? signupEmailPending,
    bool? isSubmitting,
    String? errorMessage,
    bool clearSession = false,
    bool clearPendingPhone = false,
    bool clearError = false,
  }) {
    return AuthState(
      session: clearSession ? null : (session ?? this.session),
      pendingPhoneE164: clearPendingPhone
          ? null
          : (pendingPhoneE164 ?? this.pendingPhoneE164),
      qaAccessRequired: clearPendingPhone
          ? false
          : (qaAccessRequired ?? this.qaAccessRequired),
      signupEmailPending: signupEmailPending ?? this.signupEmailPending,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  TokenStore get _tokens => ref.read(tokenStoreProvider);
  ApiClient get _api => ref.read(apiClientProvider);

  @override
  AuthState build() {
    final tokens = _tokens;
    tokens.onExpired = _clearSession;
    ref.onDispose(() => tokens.onExpired = null);
    unawaited(Future.microtask(_restoreSession));
    return const AuthState();
  }

  Future<void> _restoreSession() async {
    final tokens = _tokens;
    final generation = tokens.generation;
    final refresh = await tokens.storedRefreshToken();
    if (refresh == null ||
        tokens.generation != generation ||
        state.isSubmitting ||
        state.pendingPhoneE164 != null)
      return;
    tokens.startSession(null, refresh);
    try {
      if (!await _api.refreshSession()) return;
      final profile =
          await _api.get('/v1/me', auth: true) as Map<String, dynamic>;
      if (tokens.generation != generation + 1 ||
          state.isSubmitting ||
          state.pendingPhoneE164 != null)
        return;
      final userId = profile['userId'] as String;
      state = AuthState(
        signupEmailPending: profile['signupEmailPending'] == true,
        session: AuthSession(
          userId: userId,
          phoneE164: profile['phone'] as String,
          accessToken: tokens.accessToken!,
          roles: (profile['roles'] as List).cast<String>(),
          accountStatus: profile['accountStatus'] as String? ?? 'active',
          warnMessage: profile['warnMessage'] as String?,
        ),
      );
      await _hydrateRepos(userId);
    } catch (_) {
      // The sign-in screen remains usable if the server cannot restore the session.
    }
  }

  Future<bool> submitPhone(String localDigits) async {
    final cleaned = localDigits.replaceAll(RegExp(r'\D'), '');
    if (cleaned.length != AppConstants.localPhoneLength) {
      state = state.copyWith(
        errorMessage: authErrorPhoneDigits,
        clearError: false,
      );
      return false;
    }

    state = state.copyWith(isSubmitting: true, clearError: true);
    final e164 = '${AppConstants.phoneCountryCode}$cleaned';
    try {
      final response = await _api.post(
        '/v1/auth/otp/request',
        body: {'phone': e164},
      );
      state = state.copyWith(
        pendingPhoneE164: e164,
        qaAccessRequired:
            response is Map && response['qaAccessRequired'] == true,
        isSubmitting: false,
        clearError: true,
      );
      return true;
    } on ApiException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (_) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: authErrorApiUnreachable,
      );
      return false;
    }
  }

  Future<bool> verifyOtp(String code, {String? qaKey}) async {
    final pending = state.pendingPhoneE164;
    if (pending == null) {
      state = state.copyWith(errorMessage: authErrorStartAgain);
      return false;
    }

    final cleaned = code.replaceAll(RegExp(r'\D'), '');
    state = state.copyWith(isSubmitting: true, clearError: true);

    try {
      final raw = await _api.post(
        '/v1/auth/otp/verify',
        body: {
          'phone': pending,
          'code': cleaned,
          if (state.qaAccessRequired && qaKey != null) 'qaKey': qaKey,
        },
      ) as Map<String, dynamic>;

      final accessToken = raw['accessToken'] as String;
      final userId = raw['userId'] as String;
      final phone = (raw['phone'] as String?) ?? pending;
      final roles = ((raw['roles'] as List?) ?? const [])
          .map((e) => '$e')
          .toList();
      final accountStatus = (raw['accountStatus'] as String?) ?? 'active';
      final warnMessage = raw['warnMessage'] as String?;

      _tokens.startSession(accessToken, raw['refreshToken'] as String?);
      state = AuthState(
        signupEmailPending: raw['signupEmailPending'] == true,
        session: AuthSession(
          userId: userId,
          phoneE164: phone,
          accessToken: accessToken,
          roles: roles,
          accountStatus: accountStatus,
          warnMessage: warnMessage,
        ),
      );

      await _hydrateRepos(userId);
      return true;
    } on ApiException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (_) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: authErrorOtpGateway,
      );
      return false;
    }
  }

  Future<void> completeSignupEmail({String? email}) async {
    final session = state.session;
    if (session == null || !state.signupEmailPending || state.isSubmitting) {
      return;
    }

    state = state.copyWith(isSubmitting: true, clearError: true);
    final address = email?.trim();
    try {
      await _api.patch(
        '/v1/me/signup-email',
        auth: true,
        body: {if (address != null && address.isNotEmpty) 'email': address},
      );
      if (state.session != session) return;
      state = state.copyWith(signupEmailPending: false, isSubmitting: false);
    } on ApiException catch (e) {
      if (state.session != session) return;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: e.code == 'validation_error'
            ? authErrorEmailInvalid
            : authErrorSignupEmail,
      );
    } catch (_) {
      if (state.session != session) return;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: authErrorSignupEmail,
      );
    }
  }

  Future<void> _hydrateRepos(String userId) async {
    final market = ref.read(marketRepositoryProvider);
    final food = ref.read(foodRepositoryProvider);
    final ride = ref.read(rideRepositoryProvider);
    final events = ref.read(eventsRepositoryProvider);
    if (market is ApiMarketRepository) {
      await market.refreshAuthed(userId);
    }
    if (food is ApiFoodRepository) {
      await food.refreshAuthed();
    }
    if (ride is ApiRideRepository) {
      await ride.refreshAuthed(userId);
    }
    if (events is ApiEventsRepository) {
      await events.refreshAuthed();
    }
  }

  void signOut() {
    final refresh = _tokens.refreshToken;
    if (refresh != null) {
      unawaited(_revokeSession(refresh));
    }
    _tokens.clear();
    _clearSession();
  }

  Future<void> _revokeSession(String refresh) async {
    try {
      await _api.post(
        '/v1/auth/session/revoke',
        body: {'refreshToken': refresh},
      );
    } catch (_) {
      // Local sign-out still succeeds if the device is offline.
    }
  }

  void _clearSession() {
    final market = ref.read(marketRepositoryProvider);
    if (market is ApiMarketRepository) {
      market.clearAuthed();
    }
    final food = ref.read(foodRepositoryProvider);
    if (food is ApiFoodRepository) {
      food.clearAuthed();
    }
    final events = ref.read(eventsRepositoryProvider);
    if (events is ApiEventsRepository) {
      events.clearAuthed();
    }
    final ride = ref.read(rideRepositoryProvider);
    if (ride is ApiRideRepository) ride.clearAuthed();
    state = const AuthState();
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(
  AuthNotifier.new,
);
