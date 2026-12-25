import { DatabaseSync } from 'node:sqlite';
import { createPublicKey, randomUUID, verify } from 'node:crypto';
import {
  generateAuthenticationOptions, generateRegistrationOptions,
  verifyAuthenticationResponse, verifyRegistrationResponse,
} from '@simplewebauthn/server';

export class Refusal extends Error {
  constructor(status = 400) { super('Request refused'); this.status = status; }
}

const requireThat = (condition, status) => { if (!condition) throw new Refusal(status); };
const id = value => typeof value === 'string' && /^[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}$/.test(value);
const uuid = () => randomUUID().toUpperCase();
const day = 86400;
function decode(text, limit) {
  requireThat(typeof text === 'string' && text.length > 0 && text.length <= limit);
  const bytes = Buffer.from(text, 'base64');
  requireThat(bytes.toString('base64') === text);
  return bytes;
}

// Single writer. Transactions contain no awaits. Keep passkey challenges and
// replay protection on disk so restarting the process never resets them.
export class Relay {
  constructor(file, origin, clock = () => Math.floor(Date.now() / 1000)) {
    const url = new URL(origin);
    requireThat(url.origin === origin && (url.protocol === 'https:' ||
      (url.hostname === 'localhost' && url.protocol === 'http:')));
    this.origin = origin;
    this.rpID = url.hostname;
    this.clock = clock;
    this.db = new DatabaseSync(file);
    this.db.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA secure_delete = ON;
      PRAGMA busy_timeout = 3000;
      CREATE TABLE IF NOT EXISTS passkeys (
        id TEXT PRIMARY KEY, account TEXT UNIQUE NOT NULL, publicKey BLOB NOT NULL, counter INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS devices (
        id TEXT PRIMARY KEY, publicKey TEXT UNIQUE NOT NULL, mode TEXT NOT NULL, account TEXT NOT NULL, expires INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS flows (
        flow TEXT PRIMARY KEY, device TEXT UNIQUE, publicKey TEXT, mode TEXT,
        action TEXT, account TEXT, challenge TEXT, expires INTEGER
      );
      CREATE TABLE IF NOT EXISTS requests (device TEXT, nonce TEXT, expires INTEGER, PRIMARY KEY (device, nonce));
      CREATE TABLE IF NOT EXISTS mailbox (
        sender TEXT, message TEXT, recipient TEXT, pair TEXT, kind TEXT, body TEXT,
        created INTEGER, expires INTEGER, PRIMARY KEY (sender, message)
      );
      CREATE UNIQUE INDEX IF NOT EXISTS inbox ON mailbox(recipient, message);
      CREATE TABLE IF NOT EXISTS links (
        pair TEXT PRIMARY KEY, initiator TEXT, responder TEXT, expires INTEGER,
        answered INTEGER DEFAULT 0, firstProof INTEGER DEFAULT 0, secondProof INTEGER DEFAULT 0
      );
    `);
    this.sweep();
  }

  sweep() {
    for (const table of ['requests', 'mailbox', 'links', 'flows']) {
      this.db.prepare('DELETE FROM ' + table + ' WHERE expires <= ?').run(this.clock());
    }
  }

  transaction(fn) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const result = fn();
      this.db.exec('COMMIT');
      return result;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  // Browser authorization never returns a bearer secret to a redirect URI.
  // Only the original installation can collect the verified enrollment.
  async options({ flow, action }) {
    requireThat(id(flow) && ['create', 'login'].includes(action));
    const pending = this.db.prepare('SELECT * FROM flows WHERE flow=? AND expires>? AND account IS NULL')
      .get(flow, this.clock());
    requireThat(pending, 410);
    const account = uuid();
    const create = action === 'create';
    if (create) requireThat(!this.db.prepare('SELECT id FROM devices WHERE id=?').get(pending.device));
    const label = 'Lifeboat ' + account.slice(0, 8);
    const timeout = (pending.expires - this.clock()) * 1000;
    requireThat(timeout > 0, 410);
    const options = create ? await generateRegistrationOptions({
      rpName: 'Limit Lifeboat', rpID: this.rpID, timeout,
      userID: Buffer.from(account), userName: label, userDisplayName: label,
      authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
      attestationType: 'none',
    }) : await generateAuthenticationOptions({ rpID: this.rpID, userVerification: 'required', timeout });
    const challenge = JSON.stringify({ expected: options.challenge, account });
    requireThat(this.db.prepare('UPDATE flows SET action=?, challenge=? WHERE flow=? AND account IS NULL')
      .run(action, challenge, flow).changes === 1, 410);
    return { options, device: pending.device, mode: pending.mode };
  }

  async finish({ flow, response }) {
    requireThat(id(flow) && typeof response?.id === 'string');
    const pending = this.db.prepare('SELECT * FROM flows WHERE flow=? AND expires>? AND account IS NULL')
      .get(flow, this.clock());
    requireThat(pending?.challenge, 410);
    const { expected, account } = JSON.parse(pending.challenge);
    const check = {
      response, expectedChallenge: expected, expectedOrigin: this.origin,
      expectedRPID: this.rpID, requireUserVerification: true,
    };
    let owner, save;
    if (pending.action === 'create') {
      const { verified, registrationInfo } = await verifyRegistrationResponse(check);
      requireThat(verified && registrationInfo, 401);
      const credential = registrationInfo.credential;
      owner = account;
      save = () => this.db.prepare('INSERT INTO passkeys VALUES(?,?,?,?)')
        .run(credential.id, owner, credential.publicKey, credential.counter);
    } else {
      const credential = this.db.prepare('SELECT * FROM passkeys WHERE id=?').get(response.id);
      requireThat(credential && response.response?.userHandle === Buffer.from(credential.account).toString('base64url'), 401);
      const { verified, authenticationInfo } = await verifyAuthenticationResponse({ ...check, credential });
      requireThat(verified, 401);
      owner = credential.account;
      save = () => requireThat(this.db.prepare('UPDATE passkeys SET counter=? WHERE id=? AND counter=?')
        .run(authenticationInfo.newCounter, credential.id, credential.counter).changes === 1, 409);
    }
    return this.transaction(() => {
      const known = this.db.prepare('SELECT account FROM devices WHERE id=?').get(pending.device);
      requireThat(!known || known.account === owner, 403);
      requireThat(this.db.prepare('UPDATE flows SET account=?, challenge=NULL WHERE flow=? AND expires>? AND challenge=?')
        .run(owner, flow, this.clock(), pending.challenge).changes === 1, 410);
      save();
      return { verified: true };
    });
  }

  // Verify the exact HTTP body. The domain separator prevents a signature
  // from authorizing the same JSON at a different origin or endpoint.
  device(raw, signature) {
    const request = JSON.parse(raw);
    const { device, publicKey, mode, op, timestamp, nonce, flow } = request;
    const now = this.clock();
    requireThat(id(device) && id(nonce) && ['sample', 'private'].includes(mode));
    requireThat(mode !== 'private' || this.origin.startsWith('https:'), 403);
    requireThat(Number.isSafeInteger(timestamp) && Math.abs(now - timestamp) < 90, 400);
    const pub = decode(publicKey, 44);
    requireThat(pub.length === 32);
    const key = createPublicKey({ format: 'jwk', key: {
      kty: 'OKP', crv: 'Ed25519', x: pub.toString('base64url'),
    } });
    const signed = Buffer.concat([Buffer.from('Lifeboat/device/v2\n' + this.origin + '\n'), raw]);
    requireThat(verify(null, signed, key, decode(signature, 88)), 401);
    requireThat(this.db.prepare('INSERT OR IGNORE INTO requests VALUES(?,?,?)')
      .run(device, nonce, now + 181).changes, 409);
    const known = this.db.prepare('SELECT * FROM devices WHERE id=?').get(device);
    requireThat(!known || (known.publicKey === publicKey && known.mode === mode), 403);
    if (op === 'start') {
      const token = uuid();
      this.db.prepare('INSERT OR REPLACE INTO flows(flow,device,publicKey,mode,expires) VALUES(?,?,?,?,?)')
        .run(token, device, publicKey, mode, now + 300);
      return { flow: token };
    }
    if (op === 'poll') {
      requireThat(id(flow));
      const pending = this.db.prepare('SELECT * FROM flows WHERE flow=? AND device=? AND publicKey=? AND mode=? AND expires>?')
        .get(flow, device, publicKey, mode, now);
      requireThat(pending, 410);
      if (!pending.account) return { pending: true };
      requireThat(!known || known.account === pending.account, 403);
      if (!known) {
        const active = this.db.prepare('SELECT count(*) AS n FROM devices WHERE account=? AND mode=? AND expires>?')
          .get(pending.account, mode, now);
        requireThat(active.n < 128, 403);
      }
      this.db.prepare(`INSERT INTO devices VALUES (?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET expires=excluded.expires`)
        .run(device, publicKey, mode, pending.account, pending.expires + 90 * day);
      return { account: pending.account };
    }
    requireThat(known && known.expires > now && known.account === request.account, 401);
    if (op === 'logout') {
      this.db.prepare('DELETE FROM flows WHERE device=?').run(device);
      this.db.prepare('UPDATE devices SET expires=0 WHERE id=?').run(device);
      return { signedOut: true };
    }
    requireThat(op === 'sync');
    return this.transaction(() => this.sync(known, request, now));
  }

  sync(me, { put = [], ack = [], cancel = [], cursor = 0 }, now) {
    requireThat([put, ack, cancel].every(a => Array.isArray(a) && a.length <= 32));
    requireThat(Number.isSafeInteger(cursor) && cursor >= 0);
    for (const message of ack) {
      requireThat(id(message));
      this.db.prepare('DELETE FROM mailbox WHERE recipient=? AND message=?').run(me.id, message);
    }
    for (const message of cancel) {
      requireThat(id(message));
      this.db.prepare('DELETE FROM mailbox WHERE sender=? AND message=?').run(me.id, message);
    }
    for (const packet of put) this.enqueue(me, packet, now);
    const messages = this.db.prepare(`SELECT rowid AS seq, sender AS "from", message AS id, recipient AS "to",
      pair, kind, body, created FROM mailbox WHERE recipient=? AND expires>? AND rowid>? ORDER BY rowid LIMIT 24`)
      .all(me.id, now, cursor);
    const next = messages.length === 24 ? messages.at(-1).seq : 0;
    const devices = this.db.prepare('SELECT id FROM devices WHERE account=? AND mode=? AND expires>? AND id<>? ORDER BY id')
      .all(me.account, me.mode, now, me.id).map(row => row.id);
    return { account: me.account, devices, messages, cursor: next };
  }

  enqueue(me, packet, now) {
    const { id: message, from, to, pair, kind, body, created } = packet;
    requireThat(id(message) && id(pair) && from === me.id && id(to) && to !== from);
    requireThat(Number.isSafeInteger(created) && created <= now + 60);
    requireThat(['hello', 'reply', 'proof', 'data'].includes(kind));
    const bytes = decode(body, 12000);
    const handshake = kind !== 'data';
    requireThat(['hello', 'reply'].includes(kind) ? bytes.length === 32 : bytes.length > 48);
    const expires = created + (handshake ? 600 : 7 * day);
    requireThat(expires > now, 410);
    requireThat(this.db.prepare('SELECT id FROM devices WHERE id=? AND account=? AND mode=?').get(to, me.account, me.mode), 403);
    const existing = this.db.prepare('SELECT * FROM mailbox WHERE sender=? AND message=?').get(from, message);
    if (existing) {
      requireThat(existing.recipient === to && existing.body === body && existing.kind === kind &&
        existing.pair === pair && existing.created === created, 409);
      return;
    }
    requireThat(!this.db.prepare('SELECT 1 FROM mailbox WHERE recipient=? AND message=?').get(to, message), 409);
    const link = this.db.prepare('SELECT * FROM links WHERE pair=?').get(pair);
    if (kind === 'hello') {
      if (link) requireThat(link.initiator === from && link.responder === to, 403);
      else this.db.prepare('INSERT INTO links(pair,initiator,responder,expires) VALUES(?,?,?,?)')
        .run(pair, from, to, expires);
    } else {
      const first = link?.initiator === from && link?.responder === to;
      const second = link?.responder === from && link?.initiator === to;
      requireThat((first || second) && link.expires > now, 403);
      if (kind === 'reply') {
        requireThat(second, 403);
        this.db.prepare('UPDATE links SET answered=1 WHERE pair=?').run(pair);
      } else if (kind === 'proof') {
        requireThat(link.answered, 403);
        this.db.prepare(first ? 'UPDATE links SET firstProof=1 WHERE pair=?' :
          'UPDATE links SET secondProof=1 WHERE pair=?').run(pair);
        this.db.prepare('UPDATE links SET expires=? WHERE pair=? AND firstProof=1 AND secondProof=1')
          .run(Number.MAX_SAFE_INTEGER, pair);
      } else requireThat(link.firstProof && link.secondProof, 403);
    }
    requireThat(this.db.prepare('SELECT count(*) AS n FROM mailbox WHERE recipient=?').get(to).n < 512, 429);
    this.db.prepare('INSERT INTO mailbox VALUES(?,?,?,?,?,?,?,?)')
      .run(from, message, to, pair, kind, body, created, expires);
  }
}
