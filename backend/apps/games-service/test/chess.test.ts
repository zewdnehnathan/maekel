import assert from 'node:assert/strict';
import test from 'node:test';
import { initialPosition, legalMoves, playMove, type ChessPosition } from '../src/chess.ts';
import type { BoardMove } from '../src/board-game-routes.ts';

function index(square: string) {
  return (8 - Number(square[1])) * 8 + 'abcdefgh'.indexOf(square[0]);
}

function move(uci: string): BoardMove {
  return { from: index(uci.slice(0, 2)), to: index(uci.slice(2, 4)), promotion: uci[4] as BoardMove['promotion'] };
}

function play(position: ChessPosition, ...moves: string[]) {
  for (const uci of moves) {
    const next = playMove(position, move(uci));
    assert.ok(next, `Expected ${uci} to be legal`);
    position = JSON.parse(JSON.stringify(next)) as ChessPosition;
  }
  return position;
}

test('only legal moves are allowed and checkmate records the winner', () => {
  const start = initialPosition();
  assert.equal(legalMoves(start).length, 20);
  assert.equal(playMove(start, move('e2e5')), null);
  const mate = play(start, 'f2f3', 'e7e5', 'g2g4', 'd8h4');
  assert.equal(mate.result, -1);
  assert.equal(mate.inCheck, true);
  assert.deepEqual(legalMoves(mate), []);
});

test('castling and en passant survive saved positions', () => {
  const castle = play(initialPosition(), 'e2e4', 'e7e5', 'g1f3', 'b8c6', 'f1c4', 'g8f6', 'e1g1');
  assert.equal(castle.board[index('g1')], 6);
  assert.equal(castle.board[index('f1')], 4);
  const enPassant = play(initialPosition(), 'e2e4', 'a7a6', 'e4e5', 'd7d5', 'e5d6');
  assert.equal(enPassant.board[index('d5')], 0);
  assert.equal(enPassant.board[index('d6')], 1);
});

test('promotion requires a choice and permits all four pieces', () => {
  const position = { ...initialPosition(), fen: '4k3/P7/8/8/8/8/8/4K3 w - - 0 1' };
  assert.deepEqual(
    legalMoves(position).filter((move) => move.from === index('a7')).map((move) => move.promotion).sort(),
    ['b', 'n', 'q', 'r'],
  );
  assert.equal(playMove(position, move('a7a8')), null);
  assert.equal(play(position, 'a7a8n').board[index('a8')], 2);
});

test('saved games track repetition and detect stalemate', () => {
  const cycle = ['g1f3', 'g8f6', 'f3g1', 'f6g8'];
  assert.equal(play(initialPosition(), ...cycle, ...cycle).result, 'draw');
  const position = { ...initialPosition(), fen: 'k7/8/1QK5/8/8/8/8/8 w - - 0 1' };
  assert.equal(play(position, 'b6c7').result, 'draw');
});
