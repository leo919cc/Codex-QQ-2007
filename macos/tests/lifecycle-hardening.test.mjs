import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";

if (process.platform !== "darwin") {
  test("lifecycle shell hardening", { skip: "requires macOS filesystem and process tools" }, () => {});
} else {
const here = path.dirname(fileURLToPath(import.meta.url));
const macosRoot = path.resolve(here, "..");
const scriptsRoot = path.join(macosRoot, "scripts");
const commonPath = path.join(scriptsRoot, "common-macos.sh");
const startPath = path.join(scriptsRoot, "start-dream-skin-macos.sh");
const mutatorNames = [
  "switch-theme-macos.sh",
  "customize-theme-macos.sh",
  "load-image-theme-macos.sh",
];

const tempRoot = await fs.realpath(await fs.mkdtemp("/tmp/codex-dream-skin-lifecycle-"));
const home = path.join(tempRoot, "home");
const stateRoot = path.join(home, "Library", "Application Support", "CodexDreamSkinStudio");
const logPath = path.join(stateRoot, "start-error.log");

function writeError(code = "7", line = "42") {
  return spawnSync(
    "/bin/bash",
    ["-c", '. "$1"; write_start_error_log "$2" "$3"', "_", commonPath, code, line],
    { env: { ...process.env, HOME: home }, encoding: "utf8" },
  );
}

try {
  await fs.mkdir(home, { recursive: true });

  let result = writeError();
  assert.equal(result.status, 0, result.stderr);
  let stat = await fs.lstat(logPath);
  assert.equal(stat.isFile(), true);
  assert.equal(stat.isSymbolicLink(), false);
  assert.equal(stat.mode & 0o777, 0o600);
  assert.match(
    await fs.readFile(logPath, "utf8"),
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z operation_failed exit=7 line=42\n$/,
  );

  result = writeError("9", "88");
  assert.equal(result.status, 0, result.stderr);
  assert.match(await fs.readFile(logPath, "utf8"), / operation_failed exit=9 line=88\n$/);

  result = writeError("secret-value", home);
  assert.equal(result.status, 0, result.stderr);
  const sanitizedLog = await fs.readFile(logPath, "utf8");
  assert.match(sanitizedLog, / operation_failed exit=1 line=0\n$/);
  assert.doesNotMatch(sanitizedLog, /secret-value|codex-dream-skin-lifecycle/);

  await fs.rm(logPath);
  const victim = path.join(tempRoot, "victim.txt");
  await fs.writeFile(victim, "keep-me\n", { mode: 0o600 });
  await fs.symlink(victim, logPath);
  result = writeError();
  assert.notEqual(result.status, 0, "A symlinked start-error.log must be rejected.");
  assert.equal(await fs.readFile(victim, "utf8"), "keep-me\n");
  assert.equal((await fs.lstat(logPath)).isSymbolicLink(), true);

  await fs.rm(logPath);
  await fs.mkdir(logPath);
  result = writeError();
  assert.notEqual(result.status, 0, "A directory at start-error.log must be rejected.");
  assert.deepEqual(await fs.readdir(logPath), []);

  await fs.rm(logPath, { recursive: true });
  await fs.writeFile(logPath, "public-existing-log\n", { mode: 0o644 });
  await fs.chmod(logPath, 0o644);
  result = writeError();
  assert.notEqual(result.status, 0, "A non-private existing start-error.log must be rejected.");
  assert.equal(await fs.readFile(logPath, "utf8"), "public-existing-log\n");
  assert.equal((await fs.lstat(logPath)).mode & 0o777, 0o644);

  const commonSource = await fs.readFile(commonPath, "utf8");
  const startSource = await fs.readFile(startPath, "utf8");
  assert.doesNotMatch(startSource, />>\s*"\$START_ERROR_LOG"/);
  assert.match(startSource, /write_start_error_log "\$code" "\$line"/);
  assert.match(commonSource, /mktemp "\$STATE_ROOT\/\.start-error\.XXXXXX"/);
  assert.match(commonSource, /mv -f "\$temp" "\$START_ERROR_LOG"/);

  for (const name of mutatorNames) {
    const source = await fs.readFile(path.join(scriptsRoot, name), "utf8");
    assert.doesNotMatch(
      source,
      /^\s*release_operation_lock\s*$/m,
      `${name} must retain its parent lifecycle lock through status checks and child start.`,
    );
    assert.match(source, /trap 'release_operation_lock' EXIT/);
    const decision = source.search(/(?:if )?"\$SCRIPT_DIR\/start-dream-skin-macos\.sh"|if pipe_session_is_active/);
    assert.ok(decision > 0, `${name} must contain a protected start or status decision.`);
    for (const match of source.matchAll(/^\s*trap - EXIT\s*$/gm)) {
      if (match.index > decision) continue;
      const remainder = source.slice(match.index + match[0].length, decision);
      assert.match(
        remainder,
        /trap 'release_operation_lock' EXIT/,
        `${name} clears its lifecycle trap before the protected decision without rearming it.`,
      );
    }
  }

  console.log("PASS: lifecycle locks span activation decisions and start errors use private atomic logs.");
} finally {
  await fs.rm(tempRoot, { recursive: true, force: true });
}
}
