import assert from 'node:assert/strict';
import test from 'node:test';
import { initialPosition, legalMoves, playMove, type Position } from '../src/checkers.ts';

function position(pieces: Record<number, Position['board'][number]>): Position {
  const board = initialPosition().board.map((_, square) => pieces[square] ?? 0);
  return { board, turn: 1, forcedFrom: null, result: null, positions: [] };
}

test('a regular move is legal even when a capture is available', () => {
  const start = position({ 42: 1, 46: 1, 33: -1, 17: -1 });
  const moves = legalMoves(start);
  assert.ok(moves.some(({ from, to }) => from === 42 && to === 24));
  assert.ok(moves.some(({ from, to }) => from === 42 && to === 35));
  assert.ok(moves.some(({ from, to }) => from === 46 && to === 37));

  const next = playMove(start, { from: 46, to: 37 });
  assert.ok(next);
  assert.equal(next.board[37], 1);
  assert.equal(next.board[33], -1);
  assert.equal(next.turn, -1);
  assert.equal(next.forcedFrom, null);
});

test('starting a capture locks the jumping piece until its sequence ends', () => {
  const start = position({ 42: 1, 46: 1, 33: -1, 17: -1 });
  const first = playMove(start, { from: 42, to: 24 });
  assert.ok(first);
  assert.equal(first.turn, 1);
  assert.equal(first.forcedFrom, 24);
  assert.deepEqual(legalMoves(first), [{ from: 24, to: 10, captured: 17 }]);
  assert.equal(playMove(first, { from: 46, to: 37 }), null);
  const last = playMove(first, { from: 24, to: 10 });
  assert.ok(last);
  assert.equal(last.board[33], 0);
  assert.equal(last.board[17], 0);
  assert.equal(last.result, 1);
});

test('a capture into the king row crowns the man and ends the turn', () => {
  const start = position({ 17: 1, 10: -1, 12: -1 });
  const next = playMove(start, { from: 17, to: 3 });
  assert.ok(next);
  assert.equal(next.board[3], 2);
  assert.equal(next.board[12], -1);
  assert.equal(next.forcedFrom, null);
  assert.equal(next.turn, -1);
});

test('a third occurrence of a position draws after a complete turn', () => {
  let current = position({ 56: 2, 7: -2 });
  current.positions = [`1:${current.board.join(',')}`];
  const cycle = [{ from: 56, to: 49 }, { from: 7, to: 14 }, { from: 49, to: 56 }, { from: 14, to: 7 }];
  for (const move of [...cycle, ...cycle]) {
    const next = playMove(current, move);
    assert.ok(next);
    current = next;
  }
  assert.equal(current.result, 'draw');
  assert.deepEqual(legalMoves(current), []);
});
