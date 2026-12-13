enum BoardGameStatus { pending, active, declined, finished }

enum BoardGame { checkers, chess }

typedef BoardGameMove = ({int from, int to, String? promotion});

class BoardGameMatch {
  BoardGameMatch.fromJson(Map<String, dynamic> json)
    : id = json['id'] as String,
      side = json['side'] as int,
      opponentPhoneTail = json['opponentPhoneTail'] as String,
      status = BoardGameStatus.values.byName(json['status'] as String),
      version = json['version'] as int,
      board = (json['board'] as List).cast<int>(),
      turn = json['turn'] as int,
      forcedFrom = json['forcedFrom'] as int?,
      inCheck = json['inCheck'] as bool? ?? false,
      result = json['result'],
      legalMoves = (json['legalMoves'] as List).map((move) {
        final data = move as Map<String, dynamic>;
        return (
          from: data['from'] as int,
          to: data['to'] as int,
          promotion: data['promotion'] as String?,
        );
      }).toList();

  final String id;
  final int side;
  final String opponentPhoneTail;
  final BoardGameStatus status;
  final int version;
  final List<int> board;
  final int turn;
  final int? forcedFrom;
  final bool inCheck;
  final Object? result;
  final List<BoardGameMove> legalMoves;

  bool get isIncoming => status == BoardGameStatus.pending && side == -1;
  bool get isMyTurn => status == BoardGameStatus.active && turn == side;
}
