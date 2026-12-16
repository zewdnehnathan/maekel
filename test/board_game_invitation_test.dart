import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maekel/core/network/api_client.dart';
import 'package:maekel/core/network/token_store.dart';
import 'package:maekel/features/games/components/multiplayer_board.dart';
import 'package:maekel/features/games/models/board_game_match.dart';
import 'package:maekel/features/games/providers/games_providers.dart';
import 'package:maekel/features/games/screens/board_game_screen.dart';
import 'package:maekel/features/games/services/games_api.dart';
import 'package:maekel/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final game in BoardGame.values) {
    testWidgets('${game.name} opens when the invite is accepted', (
      tester,
    ) async {
      final api = _BoardGameApi(game);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [gamesApiProvider.overrideWithValue(api)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: BoardGameScreen(game: game, matchId: 'match-id'),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Waiting for your opponent to accept'), findsOneWidget);
      expect(find.byType(MultiplayerBoard), findsNothing);

      api.accepted = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Your turn'), findsOneWidget);
      expect(find.byType(MultiplayerBoard), findsOneWidget);
      api.moved = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      final board = tester.widget<MultiplayerBoard>(
        find.byType(MultiplayerBoard),
      );
      expect(board.match.board[33], 1);
      expect(board.match.board[40], 0);
      expect(board.match.turn, -1);
    });
  }

  testWidgets('chess sends the chosen piece when a pawn promotes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final api = _BoardGameApi(BoardGame.chess)
      ..accepted = true
      ..promoting = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [gamesApiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: BoardGameScreen(game: BoardGame.chess, matchId: 'match-id'),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('a7, White Pawn'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('a8'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Promote your pawn'), findsOneWidget);
    await tester.tap(find.text('Knight'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    semantics.dispose();
    expect(api.submittedMove, (from: 8, to: 0, promotion: 'n'));
  });
}

class _BoardGameApi extends GamesApi {
  _BoardGameApi(this.expectedGame) : super(ApiClient(tokenStore: TokenStore()));

  final BoardGame expectedGame;
  bool accepted = false;
  bool promoting = false;
  bool moved = false;
  BoardGameMove? submittedMove;

  @override
  Future<BoardGameMatch> playBoardGameMove(
    BoardGame game,
    BoardGameMatch match,
    BoardGameMove move,
  ) {
    submittedMove = move;
    return fetchBoardGameMatch(game, match.id);
  }

  @override
  Future<BoardGameMatch> fetchBoardGameMatch(BoardGame game, String id) async {
    expect(game, expectedGame);
    final board = List.filled(64, 0)
      ..[promoting
              ? 8
              : moved
              ? 33
              : 40] =
          1;
    final moves = promoting
        ? [
            for (final piece in ['q', 'r', 'b', 'n'])
              {'from': 8, 'to': 0, 'promotion': piece},
          ]
        : [
            {'from': 40, 'to': 33},
          ];
    return BoardGameMatch.fromJson({
      'id': id,
      'side': 1,
      'opponentPhoneTail': '0002',
      'status': accepted ? 'active' : 'pending',
      'version': moved
          ? 2
          : accepted
          ? 1
          : 0,
      'board': board,
      'turn': moved ? -1 : 1,
      'forcedFrom': null,
      'result': null,
      'legalMoves': accepted ? moves : [],
    });
  }
}
