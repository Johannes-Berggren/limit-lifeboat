// The Swift integration test drives two independent installations over HTTP.
// Only the browser's user gesture is simulated. All verification is real.
import { createInterface } from 'node:readline';
import { once } from 'node:events';
import { Relay } from '../store.mjs';
import { server } from '../server.mjs';
import { authenticator } from './passkey.mjs';

const relay = new Relay(':memory:', 'http://localhost');
const http = server(relay);
const sign = authenticator();
http.listen(0, '127.0.0.1');
await once(http, 'listening');
relay.origin += ':' + http.address().port;
console.log(relay.origin);
setTimeout(() => process.exit(1), 60000).unref();

async function post(path, data) {
  const res = await fetch(relay.origin + '/v2/' + path, {
    method: 'POST', headers: { origin: relay.origin, 'content-type': 'application/json' },
    body: JSON.stringify(data),
  });
  if (!res.ok) throw new Error('Request refused');
  return res.json();
}
for await (const line of createInterface({ input: process.stdin })) {
  const [action, flow] = line.split(' ');
  const { options } = await post('options', { action, flow });
  const { verified } = await post('finish', { flow, response: sign(options, relay.origin) });
  console.log(verified ? 'verified' : 'failed');
}
http.close();
