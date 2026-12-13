import '../../../l10n/app_localizations.dart';

enum ChessPiece {
  pawn('♟', 'p'),
  knight('♞', 'n'),
  bishop('♝', 'b'),
  rook('♜', 'r'),
  queen('♛', 'q'),
  king('♚', 'k');

  const ChessPiece(this.glyph, this.code);
  final String glyph;
  final String code;

  String label(AppLocalizations l10n) => switch (this) {
    pawn => l10n.chessPawn,
    knight => l10n.chessKnight,
    bishop => l10n.chessBishop,
    rook => l10n.chessRook,
    queen => l10n.chessQueen,
    king => l10n.chessKing,
  };
}
