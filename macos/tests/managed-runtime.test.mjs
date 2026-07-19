import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import fsp from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { createManagedSkinRuntime } from "../scripts/injector.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const themeDir = path.resolve(here, "../presets/preset-midnight-aurora");

class FakeSession extends EventEmitter {
  constructor({ codex = true, verificationPass = true } = {}) {
    super();
    this.codex = codex;
    this.verificationPass = verificationPass;
    this.closed = false;
    this.removed = false;
    this.evaluations = [];
    this.methods = [];
  }

  async send(method) {
    if (this.closed) throw new Error("session_closed");
    this.methods.push(method);
    return {};
  }

  async evaluate(expression) {
    if (this.closed) throw new Error("session_closed");
    if (expression.includes("const markers =")) {
      this.evaluations.push("probe");
      return { markers: {}, codex: this.codex };
    }
    if (expression.includes("schemaVersion: 1,") && expression.includes("privacySafe: true")) {
      this.evaluations.push("verify");
      return {
        schemaVersion: 1,
        privacySafe: true,
        pass: this.verificationPass,
        checks: { visual: this.verificationPass },
      };
    }
    if (expression.includes("__CODEX_DREAM_SKIN_DISABLED__ = true")) {
      this.removed = true;
      return true;
    }
    this.evaluations.push("payload");
    return true;
  }

  async close() {
    this.closed = true;
  }
}

function fakeConnection({ targets, sessions }) {
  const connection = new EventEmitter();
  connection.closed = false;
  connection.getPageTargets = typeof targets === "function" ? targets : async () => targets;
  connection.attach = async (target) => {
    const session = sessions.get(target.id);
    if (!session) throw new Error("unknown_target");
    return session;
  };
  return connection;
}

async function waitUntil(predicate, message, timeoutMs = 3_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  assert.fail(message);
}

test("managed runtime probes before payload, verifies, and removes on stop", async () => {
  const session = new FakeSession();
  const connection = fakeConnection({
    targets: [{ id: "approved-page", type: "page" }],
    sessions: new Map([["approved-page", session]]),
  });
  const statuses = [];
  const runtime = createManagedSkinRuntime({
    connection,
    themeDir,
    timeoutMs: 500,
    onStatus: (status) => statuses.push(status),
  });
  const ready = await runtime.ready;
  assert.equal(ready.verification.privacySafe, true);
  assert.equal(ready.verification.pass, true);
  assert.equal(ready.targetCount, 1);
  assert.deepEqual(session.methods, ["Runtime.enable", "Page.enable"]);
  assert.deepEqual(session.evaluations.slice(0, 3), ["probe", "payload", "verify"]);
  assert.equal(Object.hasOwn(ready, "title"), false);
  assert.equal(Object.hasOwn(ready, "url"), false);
  await runtime.stop({ remove: true });
  assert.equal(session.removed, true);
  assert.equal(session.closed, true);
  assert.equal(statuses.length, 1);
});

test("a renderer that fails the Codex DOM probe never receives the payload", async () => {
  const session = new FakeSession({ codex: false });
  const connection = fakeConnection({
    targets: [{ id: "foreign-page", type: "page" }],
    sessions: new Map([["foreign-page", session]]),
  });
  const runtime = createManagedSkinRuntime({ connection, themeDir, timeoutMs: 250 });
  const readyOutcome = runtime.ready.catch((error) => error);
  await waitUntil(() => session.closed, "The rejected renderer was not detached.");
  assert.equal(session.evaluations.includes("payload"), false);
  assert.equal(session.evaluations.includes("verify"), false);
  await runtime.stop();
  assert.ok(await readyOutcome instanceof Error);
});

test("a failed refresh in one active session fails the aggregate status", async () => {
  const first = new FakeSession();
  const second = new FakeSession();
  const targets = [
    { id: "page-one", type: "page" },
    { id: "page-two", type: "page" },
  ];
  const connection = fakeConnection({
    targets,
    sessions: new Map([["page-one", first], ["page-two", second]]),
  });
  const statuses = [];
  const runtime = createManagedSkinRuntime({
    connection,
    themeDir,
    timeoutMs: 250,
    onStatus: (status) => statuses.push(status),
  });
  const ready = await runtime.ready;
  assert.equal(ready.targetCount, 2);
  assert.equal(ready.verification.pass, true);

  second.verificationPass = false;
  second.emit("Page.loadEventFired");
  await waitUntil(
    () => statuses.some((status) => status.verification.pass === false && status.targetCount === 1),
    "A failed session refresh did not fail the aggregate status.",
  );
  assert.equal(second.closed, true);
  assert.equal(first.closed, false);
  await runtime.stop();
});

test("losing every approved page publishes a zero-target failure", async () => {
  const session = new FakeSession();
  let discovery = 0;
  const connection = fakeConnection({
    targets: async () => (discovery++ === 0 ? [{ id: "page", type: "page" }] : []),
    sessions: new Map([["page", session]]),
  });
  const statuses = [];
  const runtime = createManagedSkinRuntime({
    connection,
    themeDir,
    timeoutMs: 250,
    onStatus: (status) => statuses.push(status),
  });
  await runtime.ready;
  await waitUntil(
    () => statuses.some((status) => status.verification.pass === false && status.targetCount === 0),
    "Zero approved pages did not publish a failed status.",
  );
  await runtime.stop();
});

test("an invalid watched theme reload fails closed without replacing the active payload", async (t) => {
  const temporaryRoot = await fsp.realpath(
    await fsp.mkdtemp(path.join(os.tmpdir(), "dream-skin-reload-")),
  );
  const mutableTheme = path.join(temporaryRoot, "theme");
  await fsp.cp(themeDir, mutableTheme, { recursive: true });
  await fsp.chmod(mutableTheme, 0o700);
  t.after(() => fsp.rm(temporaryRoot, { recursive: true, force: true }));

  const session = new FakeSession();
  const connection = fakeConnection({
    targets: [{ id: "page", type: "page" }],
    sessions: new Map([["page", session]]),
  });
  const statuses = [];
  const runtime = createManagedSkinRuntime({
    connection,
    themeDir: mutableTheme,
    timeoutMs: 500,
    onStatus: (status) => statuses.push(status),
  });
  const ready = await runtime.ready;
  const activeRevision = ready.themeRevision;
  await fsp.writeFile(path.join(mutableTheme, "theme.json"), "{ invalid json\n", { mode: 0o600 });
  await waitUntil(
    () => statuses.some((status) => status.verification.pass === false),
    "Invalid watched theme content did not fail the live status.",
  );
  const failed = statuses.at(-1);
  assert.equal(failed.themeRevision, activeRevision);
  assert.equal(failed.targetCount, 1);
  assert.equal(session.closed, false);
  await runtime.stop();
});
