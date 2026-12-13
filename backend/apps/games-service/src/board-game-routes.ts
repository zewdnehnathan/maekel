import {
  AppError,
  normalizePhone,
  requireAuth,
  type AccessClaims,
  type Db,
  type createService,
} from '@maekel/shared';
import { z } from 'zod';

type BoardGame = 'checkers' | 'chess';
type Side = 1 | -1;

const promotion = z.enum(['q', 'r', 'b', 'n']);
export type BoardMove = { from: number; to: number; promotion?: z.infer<typeof promotion> };

type BoardPosition = {
  board: number[];
  turn: Side;
  result: Side | 'draw' | null;
  forcedFrom?: number | null;
  inCheck?: boolean;
};

type Rules<Position extends BoardPosition> = {
  initialPosition: () => Position;
  legalMoves: (position: Position) => BoardMove[];
  playMove: (position: Position, move: BoardMove) => Position | null;
};

export function boardGameMigrations(game: BoardGame) {
  return [
    `CREATE TABLE IF NOT EXISTS ${game}_matches (
      id UUID PRIMARY KEY,
      inviter_id UUID NOT NULL,
      invitee_id UUID,
      invitee_phone TEXT,
      inviter_phone_tail TEXT NOT NULL,
      invitee_phone_tail TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'active', 'declined', 'finished')),
      position JSONB NOT NULL,
      version INT NOT NULL DEFAULT 0,
      updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      CHECK (inviter_id <> invitee_id),
      CHECK ((status = 'pending' AND invitee_id IS NULL AND invitee_phone IS NOT NULL)
          OR (status <> 'pending' AND invitee_id IS NOT NULL AND invitee_phone IS NULL))
    )`,
    `CREATE UNIQUE INDEX IF NOT EXISTS ${game}_pending_pair_idx
      ON ${game}_matches (inviter_id, invitee_phone) WHERE status = 'pending'`,
    `CREATE INDEX IF NOT EXISTS ${game}_invitations_idx
      ON ${game}_matches (invitee_phone) WHERE status = 'pending'`,
    `CREATE INDEX IF NOT EXISTS ${game}_inviter_idx ON ${game}_matches (inviter_id)`,
    `CREATE INDEX IF NOT EXISTS ${game}_invitee_idx ON ${game}_matches (invitee_id)`,
  ];
}

type Match<Position> = {
  id: string;
  inviter_id: string;
  invitee_phone_tail: string;
  inviter_phone_tail: string;
  status: 'pending' | 'active' | 'declined' | 'finished';
  position: Position;
  version: number;
};

const matchId = z.object({ id: z.uuid() });
const square = z.number().int().min(0).max(63);
const version = z.number().int().nonnegative();
const moveRequest = z.object({ from: square, to: square, version, promotion: promotion.optional() });
const membership = `(inviter_id = $1 OR invitee_id = $1
  OR (status = 'pending' AND invitee_phone = $2))`;

export function registerBoardGameRoutes<Position extends BoardPosition>(
  app: Awaited<ReturnType<typeof createService>>,
  pool: Db,
  game: BoardGame,
  rules: Rules<Position>,
) {
  const table = `${game}_matches`;
  const base = `/v1/games/${game}/matches`;

  function view(match: Match<Position>, user: AccessClaims, includeMoves = true) {
    const side: Side = match.inviter_id === user.sub ? 1 : -1;
    const { board, turn, result, forcedFrom, inCheck } = match.position;
    return {
      id: match.id,
      side,
      opponentPhoneTail: side === 1 ? match.invitee_phone_tail : match.inviter_phone_tail,
      status: match.status,
      version: match.version,
      board,
      turn,
      forcedFrom: forcedFrom ?? null,
      inCheck,
      result,
      legalMoves: includeMoves && match.status === 'active' && turn === side
        ? rules.legalMoves(match.position).map(({ from, to, promotion }) => ({ from, to, promotion }))
        : [],
    };
  }

  function staleMatch(): never {
    throw new AppError('The match changed. Refresh and try again.', 409, `${game}_match_changed`);
  }

  async function getMatch(id: string, user: AccessClaims): Promise<Match<Position>> {
    const { rows } = await pool.query<Match<Position>>(
      `SELECT * FROM ${table} WHERE ${membership} AND id = $3`,
      [user.sub, user.phone, id],
    );
    if (!rows[0]) throw new AppError('Match not found', 404, 'not_found');
    return rows[0];
  }

  app.get(base, async (req, reply) => {
    const user = requireAuth(req);
    reply.header('Cache-Control', 'private, no-store');
    const { rows } = await pool.query<Match<Position>>(
      `SELECT * FROM ${table}
       WHERE ${membership} AND (status <> 'declined' OR inviter_id = $1)
       ORDER BY CASE
         WHEN status = 'pending' AND invitee_phone = $2 THEN 0
         WHEN status = 'active' THEN 1
         WHEN status = 'pending' THEN 2
         ELSE 3 END, updated_at DESC, id
       LIMIT 50`,
      [user.sub, user.phone],
    );
    return { matches: rows.map((match) => view(match, user, false)) };
  });

  app.post(base, async (req) => {
    const user = requireAuth(req);
    const body = z.object({ phone: z.string().trim().min(1).max(40) }).parse(req.body);
    const phone = normalizePhone(body.phone);
    if (phone === user.phone) {
      throw new AppError('Enter another player’s phone number', 400, `${game}_self_invite`);
    }
    const { rows } = await pool.query<Match<Position>>(
      `INSERT INTO ${table}
         (id, inviter_id, invitee_phone, inviter_phone_tail, invitee_phone_tail, position)
       VALUES ($1, $2, $3, $4, $5, $6)
       ON CONFLICT (inviter_id, invitee_phone) WHERE status = 'pending'
       DO UPDATE SET updated_at = ${table}.updated_at
       RETURNING *`,
      [crypto.randomUUID(), user.sub, phone, user.phone.slice(-4), phone.slice(-4), rules.initialPosition()],
    );
    return view(rows[0], user);
  });

  app.get(`${base}/:id`, async (req, reply) => {
    const user = requireAuth(req);
    const { id } = matchId.parse(req.params);
    reply.header('Cache-Control', 'private, no-store');
    return view(await getMatch(id, user), user);
  });

  app.post(`${base}/:id/respond`, async (req) => {
    const user = requireAuth(req);
    const { id } = matchId.parse(req.params);
    const { accept } = z.object({ accept: z.boolean() }).parse(req.body);
    const { rows } = await pool.query<Match<Position>>(
      `UPDATE ${table} SET status = $4, invitee_id = $1, invitee_phone = NULL,
         version = version + 1, updated_at = NOW()
       WHERE id = $3 AND status = 'pending' AND invitee_phone = $2 AND inviter_id <> $1
       RETURNING *`,
      [user.sub, user.phone, id, accept ? 'active' : 'declined'],
    );
    if (rows[0]) return view(rows[0], user);
    const match = await getMatch(id, user);
    if (match.inviter_id === user.sub) {
      throw new AppError('Only the invited player can respond', 403, 'forbidden');
    }
    if ((accept && (match.status === 'active' || match.status === 'finished')) ||
        (!accept && match.status === 'declined')) return view(match, user);
    return staleMatch();
  });

  app.post(`${base}/:id/moves`, async (req) => {
    const user = requireAuth(req);
    const { id } = matchId.parse(req.params);
    const body = moveRequest.parse(req.body);
    const match = await getMatch(id, user);
    if (match.status !== 'active' || body.version !== match.version) return staleMatch();
    const side = match.inviter_id === user.sub ? 1 : -1;
    if (match.position.turn !== side) {
      throw new AppError('Wait for your turn', 409, `${game}_wait_turn`);
    }
    const next = rules.playMove(match.position, body);
    if (!next) throw new AppError('That move is unavailable', 400, `${game}_illegal_move`);

    // A second device can read the same board, but only one update can commit.
    const { rows } = await pool.query<Match<Position>>(
      `UPDATE ${table} SET position = $2, status = $3,
         version = version + 1, updated_at = NOW()
       WHERE id = $1 AND version = $4 AND status = 'active'
       RETURNING *`,
      [id, next, next.result === null ? 'active' : 'finished', match.version],
    );
    if (!rows[0]) return staleMatch();
    return view(rows[0], user);
  });
}
