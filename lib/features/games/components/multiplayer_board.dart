import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../models/board_game_match.dart';
import '../models/chess_piece.dart';

class MultiplayerBoard extends StatelessWidget {
  const MultiplayerBoard({
    super.key,
    required this.game,
    required this.match,
    required this.selected,
    required this.onSquare,
  });

  final BoardGameMatch match;
  final BoardGame game;
  final int? selected;
  final ValueChanged<int>? onSquare;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sources = match.legalMoves.map((move) => move.from).toSet();
    final targets = match.legalMoves
        .where((move) => move.from == selected)
        .map((move) => move.to)
        .toSet();

    return Directionality(
      textDirection: TextDirection.ltr,
      child: AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Material(
            child: GridView.builder(
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 8,
              ),
              itemCount: 64,
              itemBuilder: (context, index) {
                final square = match.side == 1 ? index : 63 - index;
                final row = square ~/ 8;
                final column = square % 8;
                final dark = (row + column).isOdd;
                final piece = match.board[square];
                final isChess = game == BoardGame.chess;
                final chessPiece = isChess && piece != 0
                    ? ChessPiece.values[piece.abs() - 1]
                    : null;
                final isSelected = square == selected;
                final isDestination = targets.contains(square);
                final canSelect = sources.contains(square);
                final coordinate =
                    '${String.fromCharCode(97 + column)}${8 - row}';
                final pieceLabel = piece > 0
                    ? l10n.checkersRed
                    : l10n.checkersIvory;
                final label = chessPiece != null
                    ? l10n.chessPieceSquare(
                        coordinate,
                        piece > 0 ? l10n.chessWhite : l10n.chessBlack,
                        chessPiece.label(l10n),
                      )
                    : switch (piece.abs()) {
                        1 => l10n.checkersPieceSquare(coordinate, pieceLabel),
                        2 => l10n.checkersKingSquare(coordinate, pieceLabel),
                        _ => coordinate,
                      };

                return Semantics(
                  label: label,
                  selected: isSelected ? true : null,
                  child: Ink(
                    color:
                        chessPiece == ChessPiece.king &&
                            match.inCheck &&
                            piece.sign == match.turn
                        ? const Color(0xFFAA4650)
                        : isSelected
                        ? const Color(0xFF346B64)
                        : isChess
                        ? (dark
                              ? const Color(0xFF557A72)
                              : const Color(0xFFE1DBBD))
                        : dark
                        ? const Color(0xFF233C4E)
                        : const Color(0xFFD2DFE2),
                    child: InkWell(
                      onTap: onSquare != null && (canSelect || isDestination)
                          ? () => onSquare!(square)
                          : null,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final size = constraints.maxWidth;
                          return isChess
                              ? _chessSquare(
                                  size: size,
                                  piece: chessPiece,
                                  white: piece > 0,
                                  dark: dark,
                                  destination: isDestination,
                                  index: index,
                                  coordinate: coordinate,
                                )
                              : _checkersSquare(
                                  size,
                                  piece,
                                  canSelect,
                                  isDestination,
                                );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

Widget _chessSquare({
  required double size,
  required ChessPiece? piece,
  required bool white,
  required bool dark,
  required bool destination,
  required int index,
  required String coordinate,
}) {
  final coordinateStyle = TextStyle(
    color: dark ? Colors.white : const Color(0xFF20332A),
    fontSize: size * 0.19,
    fontWeight: FontWeight.w700,
  );
  return ExcludeSemantics(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (piece != null)
          Center(
            child: Text(
              piece.glyph,
              style: TextStyle(
                fontFamily: 'Segoe UI Symbol',
                fontFamilyFallback: const [
                  'Noto Sans Symbols 2',
                  'DejaVu Sans',
                ],
                fontSize: size * 0.75,
                height: 1,
                color: white
                    ? const Color(0xFFFFF7DE)
                    : const Color(0xFF152521),
                shadows: [
                  Shadow(
                    color: white
                        ? const Color(0xFF122924)
                        : const Color(0xFFDAE9D6),
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        if (destination)
          Center(
            child: Container(
              width: size * (piece == null ? 0.24 : 0.91),
              height: size * (piece == null ? 0.24 : 0.91),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: piece == null
                    ? const Color(0xFF183E32).withValues(alpha: 0.65)
                    : null,
                border: piece != null
                    ? Border.all(color: const Color(0xFFF9D475), width: 2)
                    : null,
              ),
            ),
          ),
        if (index % 8 == 0)
          Positioned(
            left: 2,
            top: 1,
            child: Text(coordinate[1], style: coordinateStyle),
          ),
        if (index ~/ 8 == 7)
          Positioned(
            right: 2,
            bottom: 0,
            child: Text(coordinate[0], style: coordinateStyle),
          ),
      ],
    ),
  );
}

Widget _checkersSquare(
  double size,
  int piece,
  bool canSelect,
  bool isDestination,
) {
  if (piece != 0) {
    return Center(
      child: Container(
        width: size * 0.75,
        height: size * 0.75,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: piece > 0 ? const Color(0xFFB9344D) : const Color(0xFFF2DBA6),
          border: Border.all(
            width: canSelect ? 2 : 1,
            color: canSelect
                ? const Color(0xFF9BF2DA)
                : const Color(0xFF101F2A),
          ),
          boxShadow: const [
            BoxShadow(color: Colors.black45, offset: Offset(0, 2)),
          ],
        ),
        child: piece.abs() == 2
            ? Icon(
                Icons.stars_rounded,
                size: size * 0.49,
                color: piece > 0 ? Colors.white : const Color(0xFF63440F),
              )
            : null,
      ),
    );
  }
  if (isDestination) {
    return Center(
      child: Container(
        width: size * 0.27,
        height: size * 0.27,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: Color(0xFF9BF2DA),
        ),
      ),
    );
  }
  return const SizedBox.expand();
}
