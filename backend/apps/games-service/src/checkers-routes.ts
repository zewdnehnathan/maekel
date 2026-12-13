import {
  AppError,
  normalizePhone,
  requireAuth,
  type AccessClaims,
  type Db,
  type createService,
} from '@maekel/shared';
import { z } from 'zod';
import { initialPosition, legalMoves, playMove, type Position, type Side } from './checkers.js';

export const checkersMigrations = [
  `CREATE TABLE IF NOT EXISTS checkers_matches (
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
  `CREATE UNIQUE INDEX IF NOT EXISTS checkers_pending_pair_idx
    ON checkers_matches (inviter_id, invitee_phone) WHERE status = 'pending'`,
  `CREATE INDEX IF NOT EXISTS checkers_invitations_idx
    ON checkers_matches (invitee_phone) WHERE status = 'pending'`,
  `CREATE INDEX IF NOT EXISTS checkers_inviter_idx ON checkers_matches (inviter_id)`,
  `CREATE INDEX IF NOT EXISTS checkers_invitee_idx ON checkers_matches (invitee_id)`,
];

type Match = {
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
const membership = `(inviter_id = $1 OR invitee_id = $1
  OR (status = 'pending' AND invitee_phone = $2))`;

function view(match: Match, user: AccessClaims, includeMoves = true) {
  const side: Side = match.inviter_id === user.sub ? 1 : -1;
  const { board, turn, result, forcedFrom } = match.position;
  return {
    id: match.id,
    side,
    opponentPhoneTail: side === 1 ? match.invitee_phone_tail : match.inviter_phone_tail,
    status: match.status,
    version: match.version,
    board,
    turn,
    forcedFrom,
    result,
    legalMoves: includeMoves && match.status === 'active' && turn === side
      ? legalMoves(match.position).map(({ from, to }) => ({ from, to }))
      : [],
  };
}

function staleMatch(): never {
  throw new AppError('The match changed. Refresh and try again.', 409, 'checkers_match_changed');
}

export function registerCheckersRoutes(app: Awaited<ReturnType<typeof createService>>, pool: Db) {
  const base = '/v1/games/checkers/matches';

  async function getMatch(id: string, user: AccessClaims): Promise<Match> {
    const { rows } = await pool.query<Match>(
      `SELECT * FROM checkers_matches WHERE ${membership} AND id = $3`,
      [user.sub, user.phone, id],
    );
    if (!rows[0]) throw new AppError('Match not found', 404, 'not_found');
    return rows[0];
  }

  app.get(base, async (req, reply) => {
    const user = requireAuth(req);
    reply.header('Cache-Control', 'private, no-store');
    const { rows } = await pool.query<Match>(
      `SELECT * FROM checkers_matches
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
      throw new AppError('Enter another player’s phone number', 400, 'checkers_self_invite');
    }
    const { rows } = await pool.query<Match>(
      `INSERT INTO checkers_matches
         (id, inviter_id, invitee_phone, inviter_phone_tail, invitee_phone_tail, position)
       VALUES ($1, $2, $3, $4, $5, $6)
       ON CONFLICT (inviter_id, invitee_phone) WHERE status = 'pending'
       DO UPDATE SET updated_at = checkers_matches.updated_at
       RETURNING *`,
      [crypto.randomUUID(), user.sub, phone, user.phone.slice(-4), phone.slice(-4), initialPosition()],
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
    const { rows } = await pool.query<Match>(
      `UPDATE checkers_matches SET status = $4, invitee_id = $1, invitee_phone = NULL,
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
    const body = z.object({ from: square, to: square, version }).parse(req.body);
    const match = await getMatch(id, user);
    if (match.status !== 'active' || body.version !== match.version) return staleMatch();
    const side = match.inviter_id === user.sub ? 1 : -1;
    if (match.position.turn !== side) {
      throw new AppError('Wait for your turn', 409, 'checkers_wait_turn');
    }
    const next = playMove(match.position, body);
    if (!next) throw new AppError('That move is unavailable', 400, 'checkers_illegal_move');

    // A second device can read the same board, but only one update can commit.
    const { rows } = await pool.query<Match>(
      `UPDATE checkers_matches SET position = $2, status = $3,
         version = version + 1, updated_at = NOW()
       WHERE id = $1 AND version = $4 AND status = 'active'
       RETURNING *`,
      [id, next, next.result === null ? 'active' : 'finished', match.version],
    );
    if (!rows[0]) return staleMatch();
    return view(rows[0], user);
  });
}
