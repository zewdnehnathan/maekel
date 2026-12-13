import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maekel/core/network/api_client.dart';
import 'package:maekel/core/network/token_store.dart';
import 'package:maekel/features/games/components/checkers_board.dart';
import 'package:maekel/features/games/models/checkers_match.dart';
import 'package:maekel/features/games/providers/games_providers.dart';
import 'package:maekel/features/games/screens/checkers_screen.dart';
import 'package:maekel/features/games/services/games_api.dart';
import 'package:maekel/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a waiting player sees the board when the invite is accepted', (
    tester,
  ) async {
    final api = _CheckersApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [gamesApiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: CheckersScreen(matchId: 'match-id'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Waiting for your opponent to accept'), findsOneWidget);
    expect(find.byType(CheckersBoard), findsNothing);

    api.accepted = true;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('Your turn'), findsOneWidget);
    expect(find.byType(CheckersBoard), findsOneWidget);
  });
}

class _CheckersApi extends GamesApi {
  _CheckersApi() : super(ApiClient(tokenStore: TokenStore()));

  bool accepted = false;

  @override
  Future<CheckersMatch> fetchCheckersMatch(String id) async {
    final board = List.filled(64, 0)..[40] = 1;
    return CheckersMatch.fromJson({
      'id': id,
      'side': 1,
      'opponentPhoneTail': '0002',
      'status': accepted ? 'active' : 'pending',
      'version': accepted ? 1 : 0,
      'board': board,
      'turn': 1,
      'forcedFrom': null,
      'result': null,
      'legalMoves': accepted ? [{'from': 40, 'to': 33}] : [],
    });
  }
}
