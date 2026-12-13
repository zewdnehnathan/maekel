import { Chess, type Square } from 'chess.js';
import type { BoardMove } from './board-game-routes.js';

export type ChessPosition = {
  fen: string;
  board: number[];
  turn: 1 | -1;
  result: 1 | -1 | 'draw' | null;
  inCheck: boolean;
  positions: string[];
};

const files = 'abcdefgh';
const pieces = 'pnbrqk';

function indexOf(square: Square): number {
  return (8 - Number(square[1])) * 8 + files.indexOf(square[0]);
}

function squareAt(index: number): Square {
  return `${files[index % 8]}${8 - Math.floor(index / 8)}` as Square;
}

function snapshot(chess: Chess, history: string[]): ChessPosition {
  const fen = chess.fen();
  const fields = fen.split(' ');
  // FEN omits an en passant target when no legal capture is available.
  const key = fields.slice(0, 4).join(' ');
  const positions = fields[4] === '0' ? [key] : [...history, key];
  const turn = chess.turn() === 'w' ? 1 : -1;
  let result: ChessPosition['result'] = null;
  if (chess.isCheckmate()) result = turn === 1 ? -1 : 1;
  else if (chess.isStalemate() || chess.isInsufficientMaterial() ||
           chess.isDrawByFiftyMoves() || positions.filter((seen) => seen === key).length >= 3) {
    result = 'draw';
  }
  const board = chess.board().flat().map((piece) =>
    piece ? (pieces.indexOf(piece.type) + 1) * (piece.color === 'w' ? 1 : -1) : 0,
  );
  return { fen, board, turn, result, inCheck: chess.inCheck(), positions };
}

export function initialPosition(): ChessPosition {
  return snapshot(new Chess(), []);
}

export function legalMoves(position: ChessPosition): BoardMove[] {
  if (position.result !== null) return [];
  const chess = new Chess(position.fen);
  return chess.moves({ verbose: true }).map(({ from, to, promotion }) => ({
    from: indexOf(from), to: indexOf(to), promotion: promotion as BoardMove['promotion'],
  }));
}

export function playMove(position: ChessPosition, move: BoardMove): ChessPosition | null {
  if (position.result !== null) return null;
  const chess = new Chess(position.fen);
  const from = squareAt(move.from);
  const to = squareAt(move.to);
  const candidates = chess.moves({ square: from, verbose: true });
  if (!candidates.some((candidate) => candidate.to === to && candidate.promotion === move.promotion)) {
    return null;
  }
  chess.move({ from, to, promotion: move.promotion });
  return snapshot(chess, position.positions);
}
