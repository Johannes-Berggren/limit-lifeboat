// The Swift integration test drives three independent installations over HTTP.
// Only the browser's user gesture is simulated. All verification is real.
import { createInterface } from 'node:readline';
import { once } from 'node:events';
import { request } from 'node:http';
import { Relay } from '../store.mjs';
import { server } from '../server.mjs';
import { authenticator } from './passkey.mjs';

const relay = new Relay(':memory:', 'http://localhost');
const http = server(relay);
const sign = authenticator();
http.listen(0, '127.0.0.1');
await once(http, 'listening');
const { address, port } = http.address();
relay.origin += ':' + port;
console.log(relay.origin);
setTimeout(() => process.exit(1), 60000).unref();

async function post(path, data) {
  // Connect to the fixture's own socket, independent of proxy settings and
  // localhost resolution. Preserve the browser's Host and Origin checks.
  const req = request({
    hostname: address, port, agent: false, method: 'POST', path: '/v2/' + path,
    headers: { host: new URL(relay.origin).host, origin: relay.origin, 'content-type': 'application/json' },
  });
  const response = once(req, 'response');
  req.end(JSON.stringify(data));
  const [res] = await response;
  if (res.statusCode !== 200) throw new Error('Fixture /v2/' + path + ' returned HTTP ' + res.statusCode);
  const chunks = [];
  for await (const chunk of res) chunks.push(chunk);
  return JSON.parse(Buffer.concat(chunks));
}
for await (const line of createInterface({ input: process.stdin })) {
  const [action, flow] = line.split(' ');
  const { options } = await post('options', { action, flow });
  const { verified } = await post('finish', { flow, response: sign(options, relay.origin) });
  console.log(verified ? 'verified' : 'failed');
}
http.close();
