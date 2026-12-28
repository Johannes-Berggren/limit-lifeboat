import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes, randomUUID, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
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

// Run the actual page against the relay. Only the DOM, browser prompts and
// HTTP boundary are stand-ins. The server verifies real WebAuthn responses.
async function page(relay, device, action, prompt, delay = 0) {
  const { flow } = device.call('start');
  const elements = { h1: {}, '#status': {}, section: { hidden: true }, output: {}, button: {} };
  const source = readFileSync(new URL('../account.js', import.meta.url), 'utf8');
  let now = 0, timer;
  await runInNewContext('(async () => {\n' + source + '\n})()', {
    performance: { now: () => now },
    setTimeout(fn, delay) { timer = { fn, at: now + delay }; return timer; },
    clearTimeout(id) { if (timer === id) timer = undefined; },
    location: { hash: '#' + action + '/' + flow }, history: { replaceState() {} },
    document: { querySelector: selector => elements[selector] },
    PublicKeyCredential: {
      parseCreationOptionsFromJSON: options => options,
      parseRequestOptionsFromJSON: options => options,
    },
    navigator: { credentials: { [action === 'create' ? 'create' : 'get']: prompt } },
    btoa,
    fetch: async (path, { body }) => {
      const data = JSON.parse(body);
      try {
        const result = path === '/v2/options' ? await relay.options(data) : await relay.finish(data);
        return { ok: true, json: async () => result };
      } catch (error) {
        return { ok: false, status: error.status ?? 400 };
      }
    },
  });
  now += delay;
  await elements.button.onclick();
  return { elements, flow, get timer() { return timer; } };
}

function extensionCredential(credential) {
  const buffer = value => Uint8Array.from(Buffer.from(value, 'base64url')).buffer;
  return {
    id: credential.id, type: credential.type, rawId: buffer(credential.rawId),
    response: Object.fromEntries(Object.entries(credential.response).map(([k, v]) => [k, buffer(v)])),
  };
}

test('browser extension passkeys work without a usable credential.toJSON on either Mac', async () => {
  const relay = new Relay(':memory:', origin);
  const key = authenticator();
  const accounts = [];
  for (const action of ['create', 'login']) {
    const mac = client(relay);
    const { elements, flow } = await page(relay, mac, action, ({ publicKey }) => {
      const result = extensionCredential(key(publicKey, origin));
      if (action === 'create') result.toJSON = () => { throw new TypeError('Illegal invocation'); };
      return result;
    });
    assert.equal(elements.h1.textContent, 'Passkey verified');
    assert.equal(elements.section.hidden, true);
    accounts.push(mac.call('poll', { flow }).account);
  }
  assert.ok(accounts[0]);
  assert.equal(accounts[1], accounts[0]);
});

test('an extension response still needs user verification before enrollment', async () => {
  const relay = new Relay(':memory:', origin), mac = client(relay), key = authenticator();
  const { elements, flow } = await page(relay, mac, 'create',
    ({ publicKey }) => extensionCredential(key(publicKey, origin, false)));
  assert.match(elements['#status'].textContent, /couldn’t verify the new passkey/);
  assert.equal(elements.section.hidden, true);
  assert.equal(mac.call('poll', { flow }).pending, true);
});

test('a rejected login can retry with the original passkey and a new user prompt', async () => {
  const relay = new Relay(':memory:', origin), mac = client(relay);
  const key = authenticator(), other = authenticator();
  const account = await client(relay).connect(key, 'create');
  await client(new Relay(':memory:', origin)).connect(other, 'create');
  let prompts = 0;
  const tab = await page(relay, mac, 'login', ({ publicKey }) => {
    prompts++;
    const selected = prompts === 1 ? other : key;
    return extensionCredential(selected(publicKey, origin, prompts !== 2));
  }, 30000);
  const { elements, flow } = tab;
  assert.match(elements['#status'].textContent, /same Lifeboat item/);
  assert.equal(tab.timer.at, 300000);
  assert.equal(prompts, 1);
  assert.equal(elements.section.hidden, false);
  assert.equal(elements.button.disabled, false);
  assert.equal(mac.call('poll', { flow }).pending, true);
  await elements.button.onclick();
  assert.match(elements['#status'].textContent, /verification prompt/);
  assert.equal(tab.timer.at, 300000);
  assert.equal(elements.button.disabled, false);
  assert.equal(mac.call('poll', { flow }).pending, true);
  await elements.button.onclick();
  assert.equal(prompts, 3);
  assert.equal(tab.timer, undefined);
  assert.equal(elements.h1.textContent, 'Passkey verified');
  assert.equal(elements.section.hidden, true);
  assert.equal(mac.call('poll', { flow }).account, account);
});

test('a lost confirmation sends the user back to the app without retrying', async () => {
  const relay = new Relay(':memory:', origin), mac = client(relay), key = authenticator();
  const account = await client(relay).connect(key, 'create');
  const finish = relay.finish.bind(relay);
  relay.finish = async request => {
    await finish(request);
    throw Object.assign(new Error('lost reply'), { status: 503 });
  };
  const { elements, flow } = await page(relay, mac, 'login',
    ({ publicKey }) => extensionCredential(key(publicKey, origin)));
  assert.match(elements['#status'].textContent, /Check Trusted Macs/);
  assert.equal(elements.section.hidden, true);
  assert.equal(mac.call('poll', { flow }).account, account);
});

test('a canceled prompt can retry, but stale requests and incomplete responses stop', async () => {
  const relay = new Relay(':memory:', origin, () => 12345);
  const mac = client(relay);
  let timeout;
  const cancel = ({ publicKey }) => { timeout = publicKey.timeout; throw new Error('private detail'); };
  const canceled = await page(relay, mac, 'create', cancel, 90000);
  assert.equal(timeout, 210000);
  assert.equal(canceled.elements.button.disabled, false);
  assert.match(canceled.elements['#status'].textContent, /Unlock your password manager/);
  assert.doesNotMatch(canceled.elements['#status'].textContent, /private detail/);
  const stale = await page(relay, mac, 'login', cancel, 301000);
  assert.equal(timeout, 210000);
  assert.equal(stale.elements.section.hidden, true);
  assert.match(stale.elements['#status'].textContent, /expired/);
  const incomplete = await page(relay, mac, 'create', () => ({ response: {} }));
  assert.match(incomplete.elements['#status'].textContent, /incomplete/);
  assert.equal(mac.call('poll', { flow: incomplete.flow }).pending, true);
});

test('verified discoverable passkey, single-use challenge, expiry and device binding', async () => {
  let now = 100000;
  const relay = new Relay(':memory:', origin, () => now);
  const a = client(relay), b = client(relay), key = authenticator();
  const { flow } = a.call('start');
  assert.throws(() => b.call('poll', { flow }));
  const { options } = await relay.options({ flow, action: 'create' });
  assert.equal(options.user.displayName, options.user.name);
  assert.equal(options.timeout, 300000);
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
