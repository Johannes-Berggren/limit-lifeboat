// Swift sends both browser and device requests to the real HTTP service.
// Keep the disposable authenticator here so options never have to round-trip
// through the child process's stdin. Swift checks them against the HTTP reply.
import { once } from 'node:events';
import { Relay } from '../store.mjs';
import { server } from '../server.mjs';
import { authenticator } from './passkey.mjs';

class FixtureRelay extends Relay {
  sign = authenticator();

  async options(request) {
    const result = await super.options(request);
    const { options } = result;
    if ((options.rp?.id ?? options.rpId) !== this.rpID) throw new Error('Unexpected fixture RP');
    console.log(JSON.stringify({ options, response: this.sign(options, this.origin) }));
    return result;
  }
}

const relay = new FixtureRelay(':memory:', 'http://localhost');
const http = server(relay);
http.listen(0, '127.0.0.1');
await once(http, 'listening');
relay.origin += ':' + http.address().port;
console.log(relay.origin);
setTimeout(() => process.exit(1), 60000).unref();
