import { createServer } from 'node:http';
import { readFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { Refusal, Relay } from './store.mjs';

const assets = new Map([
  ['/', ['text/html', readFileSync(new URL('index.html', import.meta.url))]],
  ['/account.js', ['text/javascript', readFileSync(new URL('account.js', import.meta.url))]],
  ['/account.css', ['text/css', readFileSync(new URL('account.css', import.meta.url))]],
]);

export function server(relay) {
  let budget = 600;
  const timer = setInterval(() => { budget = 600; relay.sweep(); }, 60000);
  timer.unref();
  const http = createServer({ requestTimeout: 15000, headersTimeout: 10000 }, async (req, res) => {
    res.setHeader('Content-Security-Policy', "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    try {
      if (req.headers.host !== new URL(relay.origin).host) throw new Refusal(403);
      if (req.method === 'GET' && assets.has(req.url)) {
        const [mime, bytes] = assets.get(req.url);
        res.writeHead(200, { 'content-type': mime + '; charset=utf-8' });
        return res.end(bytes);
      }
      if (req.method !== 'POST' || req.headers['content-type'] !== 'application/json') throw new Refusal(415);
      if (--budget < 0) throw new Refusal(429);
      let size = 0;
      const chunks = [];
      for await (const chunk of req) {
        size += chunk.length;
        if (size > 500000) throw new Refusal(413);
        chunks.push(chunk);
      }
      const raw = Buffer.concat(chunks);
      let result;
      if (req.url === '/v2/device') {
        result = relay.device(raw, req.headers['x-lifeboat-signature']);
      } else {
        if (req.headers.origin !== relay.origin) throw new Refusal(403);
        if (req.url === '/v2/options') result = await relay.options(JSON.parse(raw));
        else if (req.url === '/v2/finish') result = await relay.finish(JSON.parse(raw));
        else throw new Refusal(404);
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(result));
    } catch (error) {
      const status = error instanceof Refusal ? error.status : 400;
      if (status === 429) res.setHeader('Retry-After', '60');
      res.writeHead(status);
      res.end();
    }
  });
  http.on('close', () => clearInterval(timer));
  return http;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.umask(0o077);
  const port = Number(process.env.PORT ?? 8787);
  const origin = process.env.RELAY_ORIGIN ?? 'http://localhost:' + port;
  if (new URL(origin).protocol !== 'https:' && origin !== 'http://localhost:' + port) {
    throw new Error('Use HTTPS or the default localhost origin');
  }
  const directory = resolve(process.env.RELAY_DATA ?? './.relay-data');
  mkdirSync(directory, { recursive: true, mode: 0o700 });
  const relay = new Relay(resolve(directory, 'relay.sqlite'), origin);
  server(relay).listen(port, '127.0.0.1', () => console.log('Lifeboat relay listening on loopback port', port));
}
