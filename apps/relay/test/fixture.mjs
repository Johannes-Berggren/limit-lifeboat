// Swift sends both browser and device requests to the real HTTP service.
// The pipe carries only WebAuthn options and disposable authenticator output.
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

for await (const line of createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  const options = JSON.parse(line);
  if ((options.rp?.id ?? options.rpId) !== relay.rpID) throw new Error('Unexpected fixture RP');
  console.log(JSON.stringify(sign(options, relay.origin)));
}
http.close();
