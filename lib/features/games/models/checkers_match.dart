enum CheckersStatus { pending, active, declined, finished }

typedef CheckersMove = ({int from, int to});

class CheckersMatch {
  CheckersMatch.fromJson(Map<String, dynamic> json)
    : id = json['id'] as String,
      side = json['side'] as int,
      opponentPhoneTail = json['opponentPhoneTail'] as String,
      status = CheckersStatus.values.byName(json['status'] as String),
      version = json['version'] as int,
      board = (json['board'] as List).cast<int>(),
      turn = json['turn'] as int,
      forcedFrom = json['forcedFrom'] as int?,
      result = json['result'],
      legalMoves = (json['legalMoves'] as List).map((move) {
        final data = move as Map<String, dynamic>;
        return (from: data['from'] as int, to: data['to'] as int);
      }).toList();

  final String id;
  final int side;
  final String opponentPhoneTail;
  final CheckersStatus status;
  final int version;
  final List<int> board;
  final int turn;
  final int? forcedFrom;
  final Object? result;
  final List<CheckersMove> legalMoves;

  bool get isIncoming => status == CheckersStatus.pending && side == -1;
  bool get isMyTurn => status == CheckersStatus.active && turn == side;
}
