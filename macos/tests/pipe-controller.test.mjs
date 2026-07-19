import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import fs from "node:fs";
import fsp from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { PassThrough } from "node:stream";
import test from "node:test";

import {
  buildSafeChildEnvironment,
  runController,
  writePrivateState,
} from "../scripts/pipe-controller.mjs";

test("safe child environment excludes execution hooks and credentials", () => {
  const env = buildSafeChildEnvironment({
    HOME: "/Users/test",
    USER: "test",
    LANG: "zh_CN.UTF-8",
    LC_ALL: "C",
    NODE_OPTIONS: "--require /tmp/evil.js",
    ELECTRON_RUN_AS_NODE: "1",
    DYLD_INSERT_LIBRARIES: "/tmp/evil.dylib",
    LD_PRELOAD: "/tmp/evil.so",
    OPENSSL_CONF: "/tmp/evil.cnf",
    NODE_V8_COVERAGE: "/tmp/coverage",
    SSH_AUTH_SOCK: "/tmp/agent",
    GITHUB_TOKEN: "secret",
  });
  assert.deepEqual(env, {
    PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
    HOME: "/Users/test",
    USER: "test",
    LANG: "zh_CN.UTF-8",
    LC_ALL: "C",
  });
});

test("state writes are atomic, private and refuse a symlink target", async (t) => {
  const directory = await fsp.realpath(await fsp.mkdtemp(path.join(os.tmpdir(), "dream-skin-state-")));
  t.after(() => fsp.rm(directory, { recursive: true, force: true }));
  const statePath = path.join(directory, "state.json");
  writePrivateState(statePath, { schemaVersion: 5, transport: "pipe" });
  assert.equal(fs.statSync(directory).mode & 0o777, 0o700);
  assert.equal(fs.statSync(statePath).mode & 0o777, 0o600);
  assert.deepEqual(JSON.parse(await fsp.readFile(statePath, "utf8")), {
    schemaVersion: 5,
    transport: "pipe",
  });
  await fsp.rm(statePath);
  await fsp.symlink(path.join(directory, "outside.json"), statePath);
  assert.throws(() => writePrivateState(statePath, { unsafe: true }), /must not be a symlink/);
  await fsp.rm(statePath);
  writePrivateState(statePath, { schemaVersion: 5, marker: "original" });
  assert.throws(
    () => writePrivateState(statePath, { payload: "x".repeat(70_000) }),
    /size limit/,
  );
  assert.equal(JSON.parse(await fsp.readFile(statePath, "utf8")).marker, "original");

  const outside = path.join(directory, "outside-state");
  const linked = path.join(directory, "linked-state");
  await fsp.mkdir(outside);
  await fsp.symlink(outside, linked);
  assert.throws(
    () => writePrivateState(path.join(linked, "state.json"), { unsafe: true }),
    /canonical|symlink/,
  );
  assert.equal(fs.existsSync(path.join(outside, "state.json")), false);
});

test("controller spawns one private-pipe child and persists privacy-safe schema 5 state", async (t) => {
  const directory = await fsp.realpath(await fsp.mkdtemp(path.join(os.tmpdir(), "dream-skin-controller-")));
  t.after(() => fsp.rm(directory, { recursive: true, force: true }));
  const bundle = path.join(directory, "Codex.app");
  const executable = path.join(bundle, "Contents", "MacOS", "Codex");
  const nodePath = path.join(bundle, "Contents", "Resources", "cua_node", "bin", "node");
  const themeDir = path.join(directory, "state", "theme");
  await fsp.mkdir(path.dirname(executable), { recursive: true });
  await fsp.mkdir(path.dirname(nodePath), { recursive: true });
  await fsp.mkdir(themeDir, { recursive: true });
  await fsp.chmod(themeDir, 0o700);
  await fsp.writeFile(executable, "fixture");
  await fsp.writeFile(nodePath, "fixture");

  const child = new EventEmitter();
  child.pid = 4567;
  child.exitCode = null;
  child.signalCode = null;
  child.stdio = [null, null, null, new PassThrough(), new PassThrough()];
  child.kill = (signal) => {
    child.signalCode = signal;
    child.emit("exit", null, signal);
    return true;
  };
  const spawnCalls = [];
  const states = [];
  let stopOptions = null;
  let finishRuntime;
  const runtimeDone = new Promise((resolve) => { finishRuntime = resolve; });

  const options = {
    codexBundle: bundle,
    codexExe: executable,
    codexVersion: "1.2.3",
    codexTeamId: "2DC432GLL2",
    themeDir,
    statePath: path.join(directory, "state", "state.json"),
    skinVersion: "1.8.0",
    instanceToken: "ab".repeat(32),
    nodePath,
    nodeVersion: "v22.1.0",
  };

  const lifecycleOrder = [];
  const running = runController(options, {
    execPath: nodePath,
    verifyRuntime() { lifecycleOrder.push("verify"); },
    spawn(command, args, spawnOptions) {
      lifecycleOrder.push("spawn");
      spawnCalls.push({ command, args, options: spawnOptions });
      setTimeout(() => {
        child.exitCode = 0;
        child.emit("exit", 0, null);
        finishRuntime();
      }, 10);
      return child;
    },
    processStartedAt: (pid) => `start-${pid}`,
    writeState(_statePath, state) { states.push(structuredClone(state)); },
    runtimeFactory() {
      return {
        ready: Promise.resolve({
          themeId: "preset-safe",
          themeRevision: "d".repeat(20),
          verification: { schemaVersion: 1, privacySafe: true, pass: true },
          targetCount: 1,
        }),
        done: runtimeDone,
        async stop(optionsValue) { stopOptions = optionsValue; },
      };
    },
    startupStabilityMs: 1,
  });
  await running;

  assert.deepEqual(lifecycleOrder, ["verify", "spawn"]);
  assert.equal(spawnCalls.length, 1);
  assert.equal(spawnCalls[0].command, executable);
  assert.deepEqual(spawnCalls[0].args, ["--remote-debugging-pipe"]);
  assert.deepEqual(spawnCalls[0].options.stdio, ["ignore", "ignore", "ignore", "pipe", "pipe"]);
  assert.equal(spawnCalls[0].options.detached, false);
  assert.equal(Object.hasOwn(spawnCalls[0].options.env, "SSH_AUTH_SOCK"), false);
  assert.deepEqual(stopOptions, { remove: false });

  const active = states.find((state) => state.session === "active");
  assert.ok(active);
  assert.equal(active.schemaVersion, 5);
  assert.equal(active.transport, "pipe");
  assert.equal(active.controllerProtocol, 1);
  assert.equal(active.verificationPass, true);
  assert.equal(active.activeThemeId, "preset-safe");
  assert.equal(active.targetCount, 1);
  const serialized = JSON.stringify(states);
  for (const forbidden of ["title", "url", "draft", "screenshot", "profile", "rendererException"]) {
    assert.equal(serialized.toLowerCase().includes(forbidden.toLowerCase()), false);
  }
});

async function controllerFixture(t, prefix) {
  const directory = await fsp.realpath(await fsp.mkdtemp(path.join(os.tmpdir(), prefix)));
  t.after(() => fsp.rm(directory, { recursive: true, force: true }));
  const bundle = path.join(directory, "Codex.app");
  const executable = path.join(bundle, "Contents", "MacOS", "Codex");
  const nodePath = path.join(bundle, "Contents", "Resources", "cua_node", "bin", "node");
  const themeDir = path.join(directory, "state", "theme");
  await fsp.mkdir(path.dirname(executable), { recursive: true });
  await fsp.mkdir(path.dirname(nodePath), { recursive: true });
  await fsp.mkdir(themeDir, { recursive: true });
  await fsp.chmod(themeDir, 0o700);
  await fsp.writeFile(executable, "fixture");
  await fsp.writeFile(nodePath, "fixture");
  return {
    options: {
      codexBundle: bundle,
      codexExe: executable,
      codexVersion: "1.2.3",
      codexTeamId: "2DC432GLL2",
      themeDir,
      statePath: path.join(directory, "state", "state.json"),
      skinVersion: "1.8.0",
      instanceToken: "cd".repeat(32),
      nodePath,
      nodeVersion: "v22.1.0",
    },
    nodePath,
  };
}

function fakeChild(pid = 7654) {
  const child = new EventEmitter();
  child.pid = pid;
  child.exitCode = null;
  child.signalCode = null;
  child.stdio = [null, null, null, new PassThrough(), new PassThrough()];
  child.signals = [];
  child.kill = (signal) => {
    child.signals.push(signal);
    child.signalCode = signal;
    child.emit("exit", null, signal);
    return true;
  };
  return child;
}

test("a post-spawn identity failure terminates only the direct child", async (t) => {
  const { options, nodePath } = await controllerFixture(t, "dream-skin-spawn-cleanup-");
  const child = fakeChild();
  let verified = false;
  await assert.rejects(runController(options, {
    execPath: nodePath,
    verifyRuntime() { verified = true; },
    spawn() { return child; },
    processStartedAt() { return ""; },
    writeState() { assert.fail("State must not be written without exact process identities."); },
    runtimeFactory() { assert.fail("Runtime must not start without exact process identities."); },
    directTermTimeoutMs: 5,
    directKillTimeoutMs: 5,
  }), /exact process start identities/);
  assert.equal(verified, true);
  assert.deepEqual(child.signals, ["SIGTERM"]);
});

test("invalid renderer status and a hanging stop fail closed without state leakage", async (t) => {
  const { options, nodePath } = await controllerFixture(t, "dream-skin-status-cleanup-");
  const child = fakeChild(8765);
  const states = [];
  let stopCalled = 0;
  await assert.rejects(runController(options, {
    execPath: nodePath,
    verifyRuntime() {},
    spawn() { return child; },
    processStartedAt: (pid) => `start-${pid}`,
    writeState(_statePath, state) { states.push(structuredClone(state)); },
    runtimeFactory() {
      return {
        ready: Promise.resolve({
          themeId: "../../private-renderer-title",
          themeRevision: "not-a-revision",
          verification: {
            schemaVersion: 1,
            privacySafe: true,
            pass: true,
            title: "private-renderer-title",
          },
          targetCount: 1,
        }),
        done: new Promise(() => {}),
        stop() {
          stopCalled += 1;
          return new Promise(() => {});
        },
      };
    },
    runtimeStopTimeoutMs: 5,
    browserCloseTimeoutMs: 5,
    connectionExitTimeoutMs: 5,
    directTermTimeoutMs: 5,
    directKillTimeoutMs: 5,
  }), /verification was not privacy-safe/);

  assert.equal(stopCalled, 1);
  assert.deepEqual(child.signals, ["SIGTERM"]);
  assert.equal(child.stdio[3].destroyed, true);
  assert.equal(child.stdio[4].destroyed, true);
  const failed = states.at(-1);
  assert.equal(failed.session, "failed");
  assert.equal(failed.failureCode, "controller_runtime_failed");
  const serialized = JSON.stringify(states);
  assert.equal(serialized.includes("private-renderer-title"), false);
  assert.equal(serialized.includes("not-a-revision"), false);
});

test("a failure published immediately after ready can never become active", async (t) => {
  const { options, nodePath } = await controllerFixture(t, "dream-skin-ready-race-");
  const child = fakeChild(9876);
  const states = [];
  const passing = {
    themeId: "preset-safe",
    themeRevision: "e".repeat(20),
    verification: { schemaVersion: 1, privacySafe: true, pass: true },
    targetCount: 1,
  };
  await assert.rejects(runController(options, {
    execPath: nodePath,
    verifyRuntime() {},
    spawn() { return child; },
    processStartedAt: (pid) => `start-${pid}`,
    writeState(_statePath, state) { states.push(structuredClone(state)); },
    runtimeFactory({ onStatus }) {
      return {
        ready: Promise.resolve().then(() => {
          onStatus(passing);
          queueMicrotask(() => onStatus({
            ...passing,
            verification: { schemaVersion: 1, privacySafe: true, pass: false },
            targetCount: 0,
          }));
          return passing;
        }),
        done: new Promise(() => {}),
        async stop() {},
      };
    },
    startupStabilityMs: 5,
    browserCloseTimeoutMs: 5,
    connectionExitTimeoutMs: 5,
    directTermTimeoutMs: 5,
    directKillTimeoutMs: 5,
  }), /verification was not privacy-safe/);
  assert.equal(states.some((state) => state.session === "active"), false);
  assert.equal(states.at(-1).session, "failed");
});
