export type Side = 1 | -1;
type Piece = 0 | Side | 2 | -2;
export type Move = { from: number; to: number };
type Jump = Move & { captured?: number };

export type Position = {
  board: Piece[];
  turn: Side;
  forcedFrom: number | null;
  result: Side | 'draw' | null;
  positions: string[];
};

function positionKey(board: Piece[], turn: Side): string {
  return `${turn}:${board.join(',')}`;
}

export function initialPosition(): Position {
  const board = Array.from({ length: 64 }, (_, square): Piece => {
    const row = Math.floor(square / 8);
    if ((row + square % 8) % 2 === 0) return 0;
    if (row < 3) return -1;
    return row > 4 ? 1 : 0;
  });
  return { board, turn: 1, forcedFrom: null, result: null, positions: [positionKey(board, 1)] };
}

function diagonals(board: Piece[], from: number, capture: boolean): Jump[] {
  const piece = board[from];
  const row = Math.floor(from / 8);
  const column = from % 8;
  const distance = capture ? 2 : 1;
  const moves: Jump[] = [];
  for (const vertical of Math.abs(piece) === 2 ? [-1, 1] : [-Math.sign(piece)]) {
    for (const horizontal of [-1, 1]) {
      const nextRow = row + vertical * distance;
      const nextColumn = column + horizontal * distance;
      if (nextRow < 0 || nextRow > 7 || nextColumn < 0 || nextColumn > 7) continue;
      const to = nextRow * 8 + nextColumn;
      if (board[to] !== 0) continue;
      if (!capture) {
        moves.push({ from, to });
        continue;
      }
      const captured = (row + vertical) * 8 + column + horizontal;
      if (board[captured] * piece < 0) moves.push({ from, to, captured });
    }
  }
  return moves;
}

export function legalMoves(position: Position): Jump[] {
  if (position.result !== null) return [];
  const { board, turn, forcedFrom } = position;
  if (forcedFrom !== null) return diagonals(board, forcedFrom, true);
  const pieces = board.flatMap((piece, index) => piece * turn > 0 ? [index] : []);
  const captures = pieces.flatMap((from) => diagonals(board, from, true));
  return captures.length > 0 ? captures : pieces.flatMap((from) => diagonals(board, from, false));
}

export function playMove(position: Position, move: Move): Position | null {
  const { turn } = position;
  const jump = legalMoves(position).find(({ from, to }) => from === move.from && to === move.to);
  if (!jump) return null;

  const { from, to, captured } = jump;
  const board = [...position.board];
  const piece = board[from];
  const isMan = Math.abs(piece) === 1;
  const promoted = isMan && Math.floor(to / 8) === (turn === 1 ? 0 : 7);
  board[from] = 0;
  board[to] = promoted ? (turn === 1 ? 2 : -2) : piece;
  if (captured !== undefined) {
    board[captured] = 0;
    if (!promoted && diagonals(board, to, true).length !== 0) {
      return { ...position, board, forcedFrom: to, positions: [] };
    }
  }

  const nextTurn = turn === 1 ? -1 : 1;
  const key = positionKey(board, nextTurn);
  // A capture or forward move by a man makes earlier positions unreachable.
  const positions = isMan || captured !== undefined ? [key] : [...position.positions, key];
  const next: Position = { board, turn: nextTurn, forcedFrom: null, result: null, positions };
  if (legalMoves(next).length === 0) next.result = turn;
  else if (positions.length >= 81 || positions.filter((seen) => seen === key).length >= 3) {
    next.result = 'draw';
  }
  return next;
}
