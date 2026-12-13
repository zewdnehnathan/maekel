import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../models/checkers_match.dart';

class CheckersBoard extends StatelessWidget {
  const CheckersBoard({
    super.key,
    required this.match,
    required this.selected,
    required this.onSquare,
  });

  final CheckersMatch match;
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
                final isSelected = square == selected;
                final isDestination = targets.contains(square);
                final canSelect = sources.contains(square);
                final coordinate =
                    '${String.fromCharCode(97 + column)}${8 - row}';
                final pieceLabel = piece > 0
                    ? l10n.checkersRed
                    : l10n.checkersIvory;
                final label = switch (piece.abs()) {
                  1 => l10n.checkersPieceSquare(coordinate, pieceLabel),
                  2 => l10n.checkersKingSquare(coordinate, pieceLabel),
                  _ => coordinate,
                };

                return Semantics(
                  label: label,
                  selected: isSelected ? true : null,
                  child: Ink(
                    color: isSelected
                        ? const Color(0xFF346B64)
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
                          if (piece != 0) {
                            return Center(
                              child: Container(
                                width: size * 0.75,
                                height: size * 0.75,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: piece > 0
                                      ? const Color(0xFFB9344D)
                                      : const Color(0xFFF2DBA6),
                                  border: Border.all(
                                    width: canSelect ? 2 : 1,
                                    color: canSelect
                                        ? const Color(0xFF9BF2DA)
                                        : const Color(0xFF101F2A),
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Colors.black45,
                                      offset: Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: piece.abs() == 2
                                    ? Icon(
                                        Icons.stars_rounded,
                                        size: size * 0.49,
                                        color: piece > 0
                                            ? Colors.white
                                            : const Color(0xFF63440F),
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
