import { randomBytes } from "node:crypto";
import {
  lstatSync,
  mkdirSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
  chmodSync,
} from "node:fs";
import path from "node:path";
import { spawn as nodeSpawn, execFileSync, spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

import { CdpPipeConnection } from "./cdp-pipe.mjs";

const scriptPath = fileURLToPath(import.meta.url);
const CONTROLLER_PROTOCOL = 1;
const STATE_SCHEMA = 5;
const START_TIMEOUT_MS = 45_000;
const STOP_TIMEOUT_MS = 12_000;
const MAX_STATE_BYTES = 65_536;
const TOKEN_PATTERN = /^[a-f0-9]{32,128}$/;

function isContained(rootPath, candidatePath) {
  const relative = path.relative(rootPath, candidatePath);
  return relative === "" || (
    !path.isAbsolute(relative) && relative !== ".." && !relative.startsWith(`..${path.sep}`)
  );
}

function requireAbsolute(value, label) {
  if (typeof value !== "string" || /[\u0000-\u001f\u007f]/u.test(value)
      || !path.isAbsolute(value) || path.normalize(value) !== value) {
    throw new Error(`${label} must be a normalized absolute path`);
  }
  return value;
}

function assertNotSymlink(targetPath, label) {
  try {
    if (lstatSync(targetPath).isSymbolicLink()) throw new Error(`${label} must not be a symlink`);
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
}

function ensurePrivateDirectory(directoryPath) {
  requireAbsolute(directoryPath, "State directory");
  const missing = [];
  let cursor = directoryPath;
  for (;;) {
    try {
      const stat = lstatSync(cursor);
      if (stat.isSymbolicLink() || !stat.isDirectory() || realpathSync(cursor) !== cursor) {
        throw new Error("State directory ancestry must be canonical and must not use symlinks");
      }
      break;
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
      missing.push(cursor);
      const parent = path.dirname(cursor);
      if (parent === cursor) throw new Error("Could not establish a safe state directory ancestor");
      cursor = parent;
    }
  }
  for (const entry of missing.reverse()) {
    mkdirSync(entry, { mode: 0o700 });
    const stat = lstatSync(entry);
    if (stat.isSymbolicLink() || !stat.isDirectory() || realpathSync(entry) !== entry) {
      throw new Error("Created state directory is not canonical");
    }
  }
  assertNotSymlink(directoryPath, "State directory");
  if (realpathSync(directoryPath) !== directoryPath) {
    throw new Error("State directory resolved outside its canonical path");
  }
  chmodSync(directoryPath, 0o700);
  const finalStat = lstatSync(directoryPath);
  if (!finalStat.isDirectory() || (finalStat.mode & 0o077) !== 0
      || (typeof process.getuid === "function" && finalStat.uid !== process.getuid())) {
    throw new Error("State directory must be private and owned by the current user");
  }
}

export function buildSafeChildEnvironment(source = process.env) {
  const safe = { PATH: "/usr/bin:/bin:/usr/sbin:/sbin" };
  for (const name of ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL", "__CF_USER_TEXT_ENCODING"]) {
    if (typeof source[name] === "string" && source[name]) safe[name] = source[name];
  }
  for (const [name, value] of Object.entries(source)) {
    if (/^LC_[A-Z_]+$/.test(name) && typeof value === "string" && value) safe[name] = value;
  }
  return safe;
}

export function writePrivateState(statePath, state) {
  const stateRoot = path.dirname(statePath);
  ensurePrivateDirectory(stateRoot);
  if (!isContained(stateRoot, statePath) || path.dirname(statePath) !== stateRoot) {
    throw new Error("State file must be a direct child of its private directory");
  }
  assertNotSymlink(statePath, "State file");
  const serialized = `${JSON.stringify(state, null, 2)}\n`;
  if (Buffer.byteLength(serialized) > MAX_STATE_BYTES) {
    throw new Error("State payload exceeds the private state size limit");
  }
  const temporary = path.join(
    stateRoot,
    `.state-${process.pid}-${randomBytes(12).toString("hex")}.tmp`,
  );
  try {
    writeFileSync(temporary, serialized, {
      flag: "wx",
      mode: 0o600,
    });
    renameSync(temporary, statePath);
    chmodSync(statePath, 0o600);
  } finally {
    rmSync(temporary, { force: true });
  }
}

function processStartedAt(pid) {
  try {
    return execFileSync("/bin/ps", ["-p", String(pid), "-o", "lstart="], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim().replace(/\s+/g, " ");
  } catch {
    return "";
  }
}

function verifyOfficialRuntime(options) {
  try {
    for (const [target, deep] of [
      [options.codexBundle, true],
      [options.codexExe, false],
      [options.nodePath, false],
    ]) {
      const args = ["--verify"];
      if (deep) args.push("--deep");
      args.push("--strict", target);
      const verified = spawnSync("/usr/bin/codesign", args, { stdio: "ignore" });
      if (verified.status !== 0) throw new Error("invalid_signature");
      const details = spawnSync("/usr/bin/codesign", ["-dv", "--verbose=4", target], {
        encoding: "utf8",
        stdio: ["ignore", "ignore", "pipe"],
      });
      if (details.status !== 0 || !/^TeamIdentifier=2DC432GLL2$/m.test(details.stderr || "")) {
        throw new Error("invalid_team");
      }
    }
  } catch {
    throw new Error("Official Codex runtime verification failed");
  }
}

async function raceWithTimeout(candidates, milliseconds, message) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(message)), milliseconds);
  });
  try {
    return await Promise.race([...candidates, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

function childExitPromise(child) {
  return new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", (code, signal) => resolve({ code, signal }));
  });
}

function signalPromise() {
  let cleanup = () => {};
  const promise = new Promise((resolve) => {
    const handlers = new Map();
    for (const name of ["SIGINT", "SIGTERM", "SIGHUP"]) {
      const handler = () => resolve({ signal: name });
      handlers.set(name, handler);
      process.once(name, handler);
    }
    cleanup = () => {
      for (const [name, handler] of handlers) process.off(name, handler);
    };
  });
  return { promise, cleanup };
}

function waitForExit(child, milliseconds) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return Promise.resolve();
  return Promise.race([
    new Promise((resolve) => child.once("exit", resolve)),
    new Promise((resolve) => setTimeout(resolve, milliseconds)),
  ]);
}

function parseArguments(argv) {
  const options = {};
  const allowed = new Map([
    ["--codex-bundle", "codexBundle"],
    ["--codex-exe", "codexExe"],
    ["--codex-version", "codexVersion"],
    ["--codex-team-id", "codexTeamId"],
    ["--theme-dir", "themeDir"],
    ["--state-path", "statePath"],
    ["--skin-version", "skinVersion"],
    ["--instance-token", "instanceToken"],
    ["--node-path", "nodePath"],
    ["--node-version", "nodeVersion"],
  ]);
  for (let index = 0; index < argv.length; index += 2) {
    const name = argv[index];
    const key = allowed.get(name);
    const value = argv[index + 1];
    if (!key || value === undefined) throw new Error(`Unknown or incomplete controller argument: ${name}`);
    if (Object.hasOwn(options, key)) throw new Error(`Duplicate controller argument: ${name}`);
    options[key] = value;
  }
  for (const key of allowed.values()) {
    if (!options[key]) throw new Error(`Missing controller argument: ${key}`);
  }
  return options;
}

function validateOptions(options, expectedExecPath = process.execPath) {
  for (const [key, label] of [
    ["codexBundle", "Codex bundle"],
    ["codexExe", "Codex executable"],
    ["themeDir", "Theme directory"],
    ["statePath", "State path"],
    ["nodePath", "Node path"],
  ]) requireAbsolute(options[key], label);
  if (!isContained(options.codexBundle, options.codexExe)) {
    throw new Error("Codex executable must remain inside the signed app bundle");
  }
  assertNotSymlink(options.codexBundle, "Codex bundle");
  if (!lstatSync(options.codexBundle).isDirectory() || realpathSync(options.codexBundle) !== options.codexBundle) {
    throw new Error("Codex bundle must be a canonical directory");
  }
  for (const [filePath, label] of [
    [options.codexExe, "Codex executable"],
    [options.nodePath, "Node executable"],
  ]) {
    assertNotSymlink(filePath, label);
    const stat = lstatSync(filePath);
    if (!stat.isFile()) throw new Error(`${label} must be a regular file`);
    const canonical = realpathSync(filePath);
    if (canonical !== filePath) throw new Error(`${label} must use its canonical path`);
  }
  if (!isContained(options.codexBundle, realpathSync(options.codexExe))) {
    throw new Error("Canonical Codex executable escaped the signed app bundle");
  }
  if (!isContained(options.codexBundle, realpathSync(options.nodePath))) {
    throw new Error("Node executable escaped the signed app bundle");
  }
  if (realpathSync(expectedExecPath) !== options.nodePath) {
    throw new Error("Controller must run under the validated bundled Node executable");
  }
  assertNotSymlink(scriptPath, "Controller script");
  if (!lstatSync(scriptPath).isFile() || realpathSync(scriptPath) !== scriptPath) {
    throw new Error("Controller script must be a canonical regular file");
  }
  const stateRoot = path.dirname(options.statePath);
  ensurePrivateDirectory(stateRoot);
  assertNotSymlink(options.statePath, "State file");
  try {
    const stateStat = lstatSync(options.statePath);
    if (!stateStat.isFile() || stateStat.size > 65_536
        || (stateStat.mode & 0o077) !== 0
        || (typeof process.getuid === "function" && stateStat.uid !== process.getuid())) {
      throw new Error("Existing state file is not a private regular file");
    }
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  assertNotSymlink(options.themeDir, "Theme directory");
  const themeStat = lstatSync(options.themeDir);
  if (!themeStat.isDirectory() || realpathSync(options.themeDir) !== options.themeDir
      || (themeStat.mode & 0o077) !== 0
      || (typeof process.getuid === "function" && themeStat.uid !== process.getuid())) {
    throw new Error("Theme directory must be a canonical directory");
  }
  if (!isContained(stateRoot, options.themeDir)) {
    throw new Error("Theme directory must remain inside the private state directory");
  }
  if (!TOKEN_PATTERN.test(options.instanceToken)) throw new Error("Invalid controller instance token");
  if (options.codexTeamId !== "2DC432GLL2") throw new Error("Unexpected Codex signing team");
  for (const key of ["codexVersion", "codexTeamId", "skinVersion", "nodeVersion"]) {
    if (typeof options[key] !== "string" || options[key].length > 160 || /[\u0000-\u001f\u007f]/u.test(options[key])) {
      throw new Error(`Invalid controller metadata: ${key}`);
    }
  }
}

function baseState(options, child, deps) {
  const now = new Date().toISOString();
  const controllerStartedAt = deps.processStartedAt(process.pid);
  const codexStartedAt = deps.processStartedAt(child.pid);
  if (!controllerStartedAt || !codexStartedAt) {
    throw new Error("Could not establish exact process start identities");
  }
  return {
    schemaVersion: STATE_SCHEMA,
    transport: "pipe",
    session: "starting",
    controllerProtocol: CONTROLLER_PROTOCOL,
    controllerPid: process.pid,
    controllerStartedAt,
    controllerPath: scriptPath,
    instanceToken: options.instanceToken,
    nodePath: options.nodePath,
    nodeVersion: options.nodeVersion,
    codexBundle: options.codexBundle,
    codexExe: options.codexExe,
    codexVersion: options.codexVersion,
    codexTeamId: options.codexTeamId,
    codexPid: child.pid,
    codexStartedAt,
    engineRoot: path.resolve(path.dirname(scriptPath), ".."),
    themeDir: options.themeDir,
    skinVersion: options.skinVersion,
    platform: "macos",
    verificationPass: false,
    lastVerifiedAt: "",
    activeThemeId: "",
    themeRevision: "",
    targetCount: 0,
    startedAt: now,
    updatedAt: now,
  };
}

async function stopDirectChild(child, termTimeoutMs = 4_000, killTimeoutMs = 2_000) {
  if (!child || typeof child.kill !== "function"
      || child.exitCode !== null || child.signalCode !== null) return;
  child.kill("SIGTERM");
  await waitForExit(child, termTimeoutMs);
  if (child.exitCode === null && child.signalCode === null) {
    child.kill("SIGKILL");
    await waitForExit(child, killTimeoutMs);
  }
}

function normalizeRuntimeStatus(status) {
  const themeId = typeof status?.themeId === "string"
    && /^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/.test(status.themeId)
    ? status.themeId : "";
  const themeRevision = typeof status?.themeRevision === "string"
    && /^[a-f0-9]{20}$/.test(status.themeRevision)
    ? status.themeRevision : "";
  const targetCount = Number.isSafeInteger(status?.targetCount)
    && status.targetCount >= 0 && status.targetCount <= 32
    ? status.targetCount : 0;
  const verificationPass = status?.verification?.schemaVersion === 1
    && status.verification.privacySafe === true
    && status.verification.pass === true
    && targetCount > 0 && Boolean(themeId) && Boolean(themeRevision);
  return { themeId, themeRevision, targetCount, verificationPass };
}

export async function runController(options, dependencyOverrides = {}) {
  const deps = {
    spawn: nodeSpawn,
    processStartedAt,
    writeState: writePrivateState,
    runtimeFactory: null,
    execPath: process.execPath,
    verifyRuntime: verifyOfficialRuntime,
    runtimeStopTimeoutMs: 2_500,
    browserCloseTimeoutMs: 3_500,
    connectionExitTimeoutMs: 4_000,
    directTermTimeoutMs: 4_000,
    directKillTimeoutMs: 2_000,
    startupStabilityMs: 50,
    ...dependencyOverrides,
  };
  validateOptions(options, deps.execPath);
  if (!deps.runtimeFactory) {
    ({ createManagedSkinRuntime: deps.runtimeFactory } = await import("./injector.mjs"));
  }
  deps.verifyRuntime(options);

  let child = null;
  let connection = null;
  let runtime = null;
  let signals = null;
  let state = null;
  let active = false;
  let latestStatus = null;
  let persist = null;
  let signalStatusFailure = () => {};
  const statusFailure = new Promise((resolve) => { signalStatusFailure = resolve; });

  const stopRuntimeBounded = async (remove) => {
    if (!runtime || typeof runtime.stop !== "function") return;
    await raceWithTimeout(
      [Promise.resolve().then(() => runtime.stop({ remove }))],
      deps.runtimeStopTimeoutMs,
      "Managed runtime stop timed out",
    ).catch(() => {});
  };

  const cleanupOwnedSession = async ({ remove = true, closeBrowser = true } = {}) => {
    await stopRuntimeBounded(remove);
    if (!connection) {
      await stopDirectChild(
        child,
        deps.directTermTimeoutMs,
        deps.directKillTimeoutMs,
      ).catch(() => {});
      return;
    }
    if (closeBrowser && child && child.exitCode === null && child.signalCode === null
        && !connection.closed) {
      await Promise.race([
        connection.send("Browser.close", {}, { timeoutMs: deps.browserCloseTimeoutMs }),
        waitForExit(child, deps.browserCloseTimeoutMs),
      ]).catch(() => {});
    }
    await connection.close().catch(() => {});
    await waitForExit(child, Math.min(STOP_TIMEOUT_MS, deps.connectionExitTimeoutMs));
    if (child && child.exitCode === null && child.signalCode === null) {
      await stopDirectChild(
        child,
        deps.directTermTimeoutMs,
        deps.directKillTimeoutMs,
      ).catch(() => {});
    }
  };

  try {
    // Renderer stdout/stderr may contain private application data. They are
    // not required by the controller and are therefore never persisted.
    child = deps.spawn(options.codexExe, ["--remote-debugging-pipe"], {
      cwd: options.codexBundle,
      detached: false,
      env: buildSafeChildEnvironment(),
      stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"],
    });
    if (!child || !Number.isSafeInteger(child.pid) || !child.stdio?.[3] || !child.stdio?.[4]) {
      throw new Error("Codex did not expose the required private CDP pipe handles");
    }

    const exit = childExitPromise(child);
    state = baseState(options, child, deps);
    persist = (updates = {}) => {
      state = { ...state, ...updates, updatedAt: new Date().toISOString() };
      deps.writeState(options.statePath, state);
    };
    persist();

    connection = new CdpPipeConnection({
      commandStream: child.stdio[3],
      responseStream: child.stdio[4],
      timeoutMs: 15_000,
    });
    signals = signalPromise();
    runtime = deps.runtimeFactory({
      connection,
      themeDir: options.themeDir,
      timeoutMs: 20_000,
      onStatus(status) {
        const safeStatus = normalizeRuntimeStatus(status);
        latestStatus = safeStatus;
        if (!active) return;
        try {
          persist({
            verificationPass: safeStatus.verificationPass,
            lastVerifiedAt: safeStatus.verificationPass
              ? new Date().toISOString() : state.lastVerifiedAt,
            activeThemeId: safeStatus.themeId,
            themeRevision: safeStatus.themeRevision,
            targetCount: safeStatus.targetCount,
          });
        } catch {
          signalStatusFailure({ kind: "status-failure" });
        }
      },
    });
    if (!runtime?.ready || !runtime?.done || typeof runtime.stop !== "function") {
      throw new Error("Managed runtime contract is invalid");
    }

    const startup = await raceWithTimeout([
      runtime.ready.then((status) => ({ kind: "ready", status })),
      exit.then((result) => ({ kind: "exit", result })),
      signals.promise.then((result) => ({ kind: "signal", result })),
    ], START_TIMEOUT_MS, "Codex skin verification timed out");
    if (startup.kind === "exit") {
      throw new Error(`Codex exited before skin verification (${startup.result.code ?? startup.result.signal})`);
    }
    if (startup.kind === "signal") {
      await cleanupOwnedSession({ remove: true, closeBrowser: true });
      persist({ session: "stopped", verificationPass: false, targetCount: 0, stoppedAt: new Date().toISOString() });
      return state;
    }

    const readyStatus = normalizeRuntimeStatus(startup.status);
    const stability = await Promise.race([
      new Promise((resolve) => setTimeout(() => resolve({ kind: "stable" }), deps.startupStabilityMs)),
      exit.then((result) => ({ kind: "exit", result })),
      signals.promise.then((result) => ({ kind: "signal", result })),
    ]);
    if (stability.kind === "exit") {
      throw new Error("Codex exited during skin verification stabilization");
    }
    if (stability.kind === "signal") {
      await cleanupOwnedSession({ remove: true, closeBrowser: true });
      persist({ session: "stopped", verificationPass: false, targetCount: 0, stoppedAt: new Date().toISOString() });
      return state;
    }
    if (!readyStatus.verificationPass || (latestStatus && !latestStatus.verificationPass)) {
      throw new Error("Managed runtime verification was not privacy-safe");
    }
    latestStatus = latestStatus || readyStatus;
    active = true;
    persist({
      session: "active",
      verificationPass: true,
      lastVerifiedAt: new Date().toISOString(),
      activeThemeId: latestStatus.themeId,
      themeRevision: latestStatus.themeRevision,
      targetCount: latestStatus.targetCount,
    });

    const outcome = await Promise.race([
      runtime.done.then(() => ({ kind: "runtime" })),
      exit.then((result) => ({ kind: "exit", result })),
      signals.promise.then((result) => ({ kind: "signal", result })),
      statusFailure,
    ]);
    if (outcome.kind === "exit") {
      await cleanupOwnedSession({ remove: false, closeBrowser: false });
      persist({ session: "stopped", verificationPass: false, targetCount: 0, stoppedAt: new Date().toISOString() });
      return state;
    }
    if (outcome.kind === "signal") {
      await cleanupOwnedSession({ remove: true, closeBrowser: true });
      persist({ session: "stopped", verificationPass: false, targetCount: 0, stoppedAt: new Date().toISOString() });
      return state;
    }
    throw new Error("Managed skin runtime stopped unexpectedly");
  } catch (error) {
    await cleanupOwnedSession({ remove: true, closeBrowser: true });
    if (persist) {
      try {
        persist({
          session: "failed",
          verificationPass: false,
          activeThemeId: "",
          themeRevision: "",
          targetCount: 0,
          failureCode: "controller_runtime_failed",
          failedAt: new Date().toISOString(),
        });
      } catch {}
    }
    throw error;
  } finally {
    signals?.cleanup();
    await connection?.close().catch(() => {});
    if (child && child.exitCode === null && child.signalCode === null) {
      await stopDirectChild(
        child,
        deps.directTermTimeoutMs,
        deps.directKillTimeoutMs,
      ).catch(() => {});
    }
  }
}

async function main() {
  const options = parseArguments(process.argv.slice(2));
  await runController(options);
}

if (pathToFileURL(path.resolve(process.argv[1] || "")).href === import.meta.url) {
  main().catch(() => {
    console.error("[dream-skin-controller] controller_failed");
    process.exitCode = 1;
  });
}
