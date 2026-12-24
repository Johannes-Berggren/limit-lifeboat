import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes, randomUUID, sign } from 'node:crypto';
import { Relay } from '../store.mjs';
import { server } from '../server.mjs';
import { authenticator } from './passkey.mjs';

const id = () => randomUUID().toUpperCase();
const origin = 'https://lifeboat.test';
const bytes = n => randomBytes(n).toString('base64');

function client(relay) {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const device = id();
  const base = { device, publicKey: Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url').toString('base64'), mode: 'sample' };
  function signed(op, extra = {}) {
    const raw = Buffer.from(JSON.stringify({ ...base, op, nonce: id(), timestamp: relay.clock(), ...extra }));
    const signature = sign(null, Buffer.concat([Buffer.from('Lifeboat/device/v2\n' + origin + '\n'), raw]), privateKey);
    return [raw, signature.toString('base64')];
  }
  const call = (...args) => relay.device(...signed(...args));
  return { device, signed, call, sync: extra => call('sync', extra),
    async connect(key, action) {
      const { flow } = call('start');
      const { options } = await relay.options({ flow, action });
      await relay.finish({ flow, response: key(options, origin) });
      base.account = call('poll', { flow }).account;
      return base.account;
    },
  };
}

test('verified discoverable passkey, single-use challenge, expiry and device binding', async () => {
  let now = 100000;
  const relay = new Relay(':memory:', origin, () => now);
  const a = client(relay), b = client(relay), key = authenticator();
  const { flow } = a.call('start');
  assert.throws(() => b.call('poll', { flow }));
  const { options } = await relay.options({ flow, action: 'create' });
  assert.equal(options.authenticatorSelection.residentKey, 'required');
  await assert.rejects(relay.finish({ flow, response: key(options, 'https://other.test') }));
  await assert.rejects(relay.finish({ flow, response: key(options, origin, false) }));
  const response = key(options, origin);
  await relay.finish({ flow, response });
  await assert.rejects(relay.finish({ flow, response }));
  const account = a.call('poll', { flow }).account;
  assert.equal(await b.connect(key, 'login'), account);
  assert.deepEqual(b.sync().devices, [a.device]);
  const args = b.signed('sync');
  assert.throws(() => relay.device(args[0], a.signed('sync')[1]));
  relay.device(...args);
  assert.throws(() => relay.device(...args));
  now += 301;
  assert.throws(() => a.call('poll', { flow }));
  b.call('logout');
  assert.throws(() => b.sync());
});

test('account and pair isolation, immutable retries, acknowledgments, cancellation and expiry', async () => {
  let now = 100000;
  const relay = new Relay(':memory:', origin, () => now);
  const a = client(relay), b = client(relay), c = client(relay), key = authenticator();
  await a.connect(key, 'create');
  await b.connect(key, 'login');
  await c.connect(authenticator(), 'create');
  const pair = id();
  function packet(kind, from = a, to = b) {
    return { kind, from: from.device, to: to.device, pair, created: now, id: id(),
      body: bytes(['proof', 'data'].includes(kind) ? 60 : 32) };
  }
  const put = (...messages) => a.sync({ put: messages });
  assert.throws(() => put(packet('hello', a, c)));
  assert.throws(() => put(packet('data')));
  put(packet('hello'));
  b.sync({ put: [packet('reply', b, a), packet('proof', b, a)] });
  assert.throws(() => put(packet('data')));
  put(packet('proof'));
  const data = packet('data');
  put(data);
  put(data);
  assert.throws(() => put({ ...data, body: bytes(60) }));
  assert.deepEqual(c.sync().messages, []);
  c.sync({ ack: [data.id], cancel: [data.id] });
  const stored = b.sync().messages;
  assert.equal(stored.filter(m => m.id === data.id).length, 1);
  b.sync({ ack: stored.map(m => m.id) });
  assert.deepEqual(b.sync().messages, []);
  const newer = packet('data');
  put(newer);
  a.sync({ cancel: [newer.id] });
  assert.deepEqual(b.sync().messages, []);
  put(packet('data'));
  now += 7 * 86400;
  relay.sweep();
  assert.deepEqual(b.sync().messages, []);
  assert.throws(() => put(data));
});

test('browser endpoints enforce origin and never cache enrollment pages', async t => {
  const relay = new Relay(':memory:', origin);
  const http = server(relay);
  await new Promise(resolve => http.listen(0, '127.0.0.1', resolve));
  t.after(() => http.close());
  const url = 'http://127.0.0.1:' + http.address().port;
  relay.origin = url;
  const page = await fetch(url);
  assert.equal(page.status, 200);
  assert.equal(page.headers.get('cache-control'), 'no-store');
  const result = await fetch(url + '/v2/options', { method: 'POST',
    headers: { origin: 'https://other.test', 'content-type': 'application/json' }, body: '{}' });
  assert.equal(result.status, 403);
});
