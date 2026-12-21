// Run with Node 22+ on macOS. No inherited credentials or provider calls.
// Exercise the installed Claude Code binary, including its actual HTTP headers.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { isAbsolute, join } from "node:path";
import { promisify } from "node:util";

const exec = promisify(execFile);
const binary = process.argv[2];
assert(binary && isAbsolute(binary), "Pass the absolute path of the Claude Code executable.");
const launcher = process.argv[3];
if (launcher) assert(isAbsolute(launcher), "Pass the absolute path of ClaudeSetupTokenProbe.");

const tokens = {
  personal: "sk-ant-oat01-fixture-personal",
  team: "sk-ant-oat01-fixture-team",
  refused: "sk-ant-oat01-fixture-refused",
};

function reply(label) {
  const usage = { input_tokens: 1, output_tokens: 1 };
  const events = [
    {
      type: "message_start",
      message: { id: "msg_fixture", type: "message", role: "assistant", model: "claude-sonnet-4-6", content: [], usage },
    },
    { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } },
    { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: label } },
    { type: "content_block_stop", index: 0 },
    { type: "message_delta", delta: { stop_reason: "end_turn" }, usage },
    { type: "message_stop" },
  ];
  return events.map(event => `event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`).join("");
}

// Return the identity observed on the wire, independent of what the launcher intended.
const observed = [];
const server = createServer((request, response) => {
  request.resume();
  if (request.method !== "POST" || request.url.split("?")[0] !== "/v1/messages") {
    response.writeHead(404).end();
    return;
  }
  const label = request.headers["x-api-key"] ? "api-key" : Object.keys(tokens).find(
    name => request.headers.authorization === `Bearer ${tokens[name]}`,
  );
  observed.push(label);
  if (label === "personal" || label === "team") {
    response.writeHead(200, { "Content-Type": "text/event-stream" }).end(reply(label));
  } else {
    response.writeHead(401, { "Content-Type": "application/json" }).end(JSON.stringify({
      type: "error", error: { type: "authentication_error", message: "Synthetic rejection" },
    }));
  }
});

await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const { port } = server.address();
const sandbox = `(version 1)(allow default)(deny network*)(allow network-outbound (remote ip "localhost:${port}"))`;
const homes = [0, 1].map(() => mkdtempSync(join(tmpdir(), "lifeboat-fixture-")));

async function claude(home, args, auth = {}, input = "") {
  // Use a clean environment even when the developer's shell already has an
  // API key, provider override, proxy, config directory or Claude login.
  const env = {
    HOME: home, CFFIXED_USER_HOME: home, TMPDIR: home, PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
    CLAUDE_CONFIG_DIR: join(home, "config"),
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: "1", DISABLE_AUTOUPDATER: "1",
    ANTHROPIC_BASE_URL: `http://127.0.0.1:${port}`,
    ...auth,
  };
  const child = exec("/usr/bin/sandbox-exec", ["-p", sandbox, binary, ...args], {
    cwd: home, env, timeout: 15_000, killSignal: "SIGKILL",
  });
  child.child.stdin.end(input);
  try {
    return { code: 0, stdout: (await child).stdout };
  } catch (error) {
    if (error.code !== 1 || error.killed) throw error;
    return { code: 1, stdout: error.stdout };
  }
}

async function status(home, auth) {
  const { code, stdout } = await claude(home, ["auth", "status", "--json"], auth);
  const result = JSON.parse(stdout);
  assert.equal(code, result.loggedIn ? 0 : 1);
  return result;
}

async function turn(home, profile, stream = false) {
  const args = [
    "-p", "--max-turns", "1", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
    "--setting-sources", "", "--output-format", "stream-json", "--verbose",
  ];
  if (stream) args.push("--input-format", "stream-json");
  else args.push("fixture");
  const message = { type: "user", message: { role: "user", content: "fixture" } };
  const result = await claude(home, args, { CLAUDE_CODE_OAUTH_TOKEN: tokens[profile] },
    stream ? JSON.stringify(message) + "\n" : "");
  const events = result.stdout.trim().split("\n").map(line => JSON.parse(line));
  const last = events.findLast(event => event.type === "result");
  assert(last, "Missing result from Claude Code");
  if (profile === "refused") {
    assert.equal(result.code, 1);
    assert.equal(last.is_error, true);
    assert.equal(last.api_error_status, 401);
  } else {
    assert.equal(result.code, 0);
    assert.equal(last.is_error, false);
    assert.equal(last.result, profile);
  }
}

async function namedSession(home) {
  const commands = [
    "add home", "personal", "add office", "team", "list",
    "run home", "run office", "run home",
    "replace home", "team", "run home",
    "replace office", "refused", "run office", "run office",
    "remove home", "run home", "list", "quit",
  ];
  const child = exec("/usr/bin/sandbox-exec", [
    "-p", sandbox, launcher, "--fixture-session", binary, String(port),
  ], {
    cwd: home, timeout: 90_000, killSignal: "SIGKILL",
    env: { HOME: home, CFFIXED_USER_HOME: home, TMPDIR: home, PATH: "/usr/bin:/bin:/usr/sbin:/sbin" },
  });
  child.child.stdin.end(commands.join("\n") + "\n");
  const { stdout, stderr } = await child;
  assert(!/sk-ant-/.test(stdout + stderr), "Unexpected credential in launcher output");
  assert(!readdirSync(home).some(name => name.startsWith("lifeboat-turn.")), "Launcher left a temporary home");
  assert.match(stdout, /home \(unverified\)\noffice \(unverified\)/);
  assert.match(stdout, /Credential rejected\. Removed office from this session\. No fallback\./);
  assert.equal(stdout.match(/Unknown name\./g)?.length, 2);
  assert.match(stdout, /No names\./);
  assert.deepEqual(observed.slice(0, 4), ["personal", "team", "personal", "team"]);
  assert(observed.length > 4 && observed.slice(4).every(label => label === "refused"));
  const answers = [...stdout.matchAll(/Claude \[(\w+), unverified\]\n(\w+)/g)];
  assert.deepEqual(answers.map(([, name, result]) => [name, result]), [
    ["home", "personal"], ["office", "team"], ["home", "personal"], ["home", "team"],
  ]);
  console.log("PASS  Named launches select and replace the requested token. Rejected and removed names stop working.");
}

try {
  const [primary, secondary] = homes;
  console.log((await claude(primary, ["--version"])).stdout.trim());
  // Give the second home a different, unexpired file-backed login. A 401
  // must not silently bill it, and the override must leave it intact.
  const config = join(secondary, "config");
  mkdirSync(config, { mode: 0o700 });
  const savedPath = join(config, ".credentials.json");
  const saved = JSON.stringify({
    claudeAiOauth: {
      accessToken: "sk-ant-oat01-fixture-local",
      expiresAt: Date.now() + 3_600_000,
      scopes: ["user:inference", "user:profile"],
    },
  });
  writeFileSync(savedPath, saved, { mode: 0o600 });
  assert.equal((await status(secondary, {})).authMethod, "claude.ai");

  const auth = { CLAUDE_CODE_OAUTH_TOKEN: tokens.personal };
  const local = await status(primary, auth);
  assert.equal(local.authMethod, "oauth_token");
  assert.equal(local.loggedIn, true);
  assert.equal(local.loginExpiresAt ?? null, null);
  assert(!local.email && !local.orgId && !local.accountUuid);
  assert.equal((await status(primary, { ...auth, ANTHROPIC_API_KEY: "sk-ant-api03-fixture" })).authMethod, "api_key");
  assert.equal(observed.length, 0);
  console.log("PASS  Synthetic token accepted by status without identity. API key takes precedence.");

  await Promise.all([turn(primary, "personal"), turn(secondary, "personal", true)]);
  await Promise.all([turn(primary, "personal"), turn(secondary, "team", true)]);
  assert.deepEqual(observed.sort(), ["personal", "personal", "personal", "team"]);
  console.log("PASS  Same credential in two isolated homes. A new stream session switches independently.");

  observed.length = 0;
  await turn(secondary, "refused", true);
  assert(observed.length > 0 && observed.every(label => label === "refused"));
  assert.equal((await status(primary, {})).authMethod, "none");
  assert.equal((await status(secondary, {})).authMethod, "claude.ai");
  assert.equal(readFileSync(savedPath, "utf8"), saved);
  console.log("PASS  No fallback after rejection. The original synthetic login remains unchanged.");
  if (launcher) {
    observed.length = 0;
    await namedSession(secondary);
    assert.equal(readFileSync(savedPath, "utf8"), saved);
  }
} finally {
  server.close();
  for (const home of homes) rmSync(home, { recursive: true, force: true });
}
