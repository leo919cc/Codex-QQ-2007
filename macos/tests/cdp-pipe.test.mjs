import assert from "node:assert/strict";
import { PassThrough } from "node:stream";
import test from "node:test";

import {
  CdpPipeConnection,
  CdpProtocolError,
  normalizePageTarget,
} from "../scripts/cdp-pipe.mjs";

function harness(options = {}) {
  const commands = new PassThrough();
  const responses = new PassThrough();
  const connection = new CdpPipeConnection({
    commandStream: commands,
    responseStream: responses,
    timeoutMs: 250,
    ...options,
  });
  let buffer = Buffer.alloc(0);
  const frames = [];
  commands.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (;;) {
      const delimiter = buffer.indexOf(0);
      if (delimiter < 0) break;
      frames.push(JSON.parse(buffer.subarray(0, delimiter).toString("utf8")));
      buffer = buffer.subarray(delimiter + 1);
    }
  });
  return { commands, responses, connection, frames };
}

async function nextTurn() {
  await new Promise((resolve) => setImmediate(resolve));
}

test("normalizes only app:// page targets", () => {
  assert.deepEqual(normalizePageTarget({
    targetId: "page-1", type: "page", url: "app://codex/index.html", title: "Codex",
  }), { id: "page-1", type: "page" });
  assert.equal(normalizePageTarget({ targetId: "x", type: "page", url: "https://example.com" }), null);
  assert.equal(normalizePageTarget({ targetId: "x", type: "worker", url: "app://codex" }), null);
});

test("assembles partial NUL frames and handles coalesced responses", async () => {
  const { connection, responses, frames } = harness();
  const first = connection.send("Browser.getVersion");
  const second = connection.send("Target.getTargets");
  await nextTurn();
  assert.equal(frames.length, 2);
  const payload = Buffer.from(
    `${JSON.stringify({ id: frames[0].id, result: { product: "Codex" } })}\0`
      + `${JSON.stringify({ id: frames[1].id, result: { targetInfos: [] } })}\0`,
  );
  responses.write(payload.subarray(0, 11));
  responses.write(payload.subarray(11));
  assert.deepEqual(await first, { product: "Codex" });
  assert.deepEqual(await second, { targetInfos: [] });
  await connection.close();
});

test("routes flattened session events and evaluates by value", async () => {
  const { connection, responses, frames } = harness();
  const targetsPromise = connection.getPageTargets();
  await nextTurn();
  responses.write(`${JSON.stringify({
    id: frames[0].id,
    result: {
      targetInfos: [
        { targetId: "app", type: "page", url: "app://codex/index.html" },
        { targetId: "web", type: "page", url: "https://example.com" },
      ],
    },
  })}\0`);
  const targets = await targetsPromise;
  assert.deepEqual(targets.map((target) => target.id), ["app"]);

  const attachPromise = connection.attach(targets[0]);
  await nextTurn();
  responses.write(`${JSON.stringify({ id: frames[1].id, result: { sessionId: "session-1" } })}\0`);
  const session = await attachPromise;
  const event = new Promise((resolve) => session.once("Page.loadEventFired", resolve));
  responses.write(`${JSON.stringify({
    method: "Page.loadEventFired", sessionId: "session-1", params: { timestamp: 42 },
  })}\0`);
  assert.deepEqual(await event, { timestamp: 42 });

  const evaluated = session.evaluate("1 + 1");
  await nextTurn();
  assert.equal(frames[2].sessionId, "session-1");
  assert.equal(frames[2].method, "Runtime.evaluate");
  responses.write(`${JSON.stringify({
    id: frames[2].id,
    sessionId: "session-1",
    result: { result: { type: "number", value: 2 } },
  })}\0`);
  assert.equal(await evaluated, 2);
  await connection.close();
});

test("rejects protocol errors, timeouts, malformed and oversized frames", async (t) => {
  await t.test("protocol error", async () => {
    const { connection, responses, frames } = harness();
    const pending = connection.send("Runtime.enable");
    await nextTurn();
    responses.write(`${JSON.stringify({
      id: frames[0].id,
      error: { code: -32601, message: "not found" },
    })}\0`);
    await assert.rejects(pending, (error) => (
      error instanceof CdpProtocolError && error.code === -32601 && error.method === "Runtime.enable"
    ));
  });

  await t.test("timeout", async () => {
    const { connection } = harness({ timeoutMs: 20 });
    const pending = connection.send("Browser.getVersion");
    const [{ timer }] = connection.pending.values();
    assert.equal(timer.hasRef(), true);
    await assert.rejects(pending, /timed out/);
    assert.equal(connection.pending.size, 0);
  });

  await t.test("malformed JSON closes connection", async () => {
    const { connection, responses } = harness();
    const pending = connection.send("Browser.getVersion");
    responses.write("{bad}\0");
    await assert.rejects(pending, /malformed JSON/);
    assert.equal(connection.closed, true);
  });

  await t.test("oversized frame closes connection", async () => {
    const { connection, responses } = harness({ maxFrameBytes: 32 });
    const pending = connection.send("X");
    responses.write(Buffer.alloc(33, 65));
    await assert.rejects(pending, /frame size limit/);
    assert.equal(connection.closed, true);
  });

  await t.test("oversized chunk containing a delimiter is rejected before concatenation", async () => {
    const { connection, responses } = harness({ maxFrameBytes: 32 });
    const pending = connection.send("X");
    const oversized = Buffer.alloc(4_096, 65);
    oversized[oversized.length - 1] = 0;
    responses.write(oversized);
    await assert.rejects(pending, /frame size limit/);
    assert.equal(connection.closed, true);
    assert.equal(connection.buffer.length, 0);
  });

  await t.test("many bounded frames do not retain a large chunk through a trailing fragment", async () => {
    const { connection, responses } = harness({ maxFrameBytes: 32 });
    const incoming = Buffer.from(`${'{"method":"X"}\0'.repeat(200)}abc`);
    responses.write(incoming);
    assert.equal(connection.closed, false);
    assert.equal(connection.buffer.toString("utf8"), "abc");
    assert.notEqual(connection.buffer.buffer, incoming.buffer);
    await connection.close();
  });
});

test("rejects pending work when the response pipe closes", async () => {
  const { connection, responses } = harness();
  const pending = connection.send("Browser.getVersion");
  responses.end();
  await assert.rejects(pending, /response pipe closed/);
  assert.equal(connection.closed, true);
});
