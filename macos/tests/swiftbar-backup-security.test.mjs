import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const macosRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const installSource = fs.readFileSync(
  path.join(macosRoot, "scripts", "install-menubar-macos.sh"), "utf8");
const restoreSource = fs.readFileSync(
  path.join(macosRoot, "scripts", "restore-dream-skin-macos.sh"), "utf8");

function extractHeredoc(source, label) {
  const match = source.match(new RegExp(`<<'${label}'\\n([\\s\\S]*?)\\n${label}`));
  assert.ok(match, `Could not find ${label} in the runtime script.`);
  return match[1];
}

const installValidator = extractHeredoc(installSource, "SWIFTBAR_BACKUP_VALIDATE_NODE");
const restoreValidator = extractHeredoc(restoreSource, "SWIFTBAR_BACKUP_VALIDATE_NODE");
const backupCreator = extractHeredoc(installSource, "SWIFTBAR_BACKUP_CREATE_NODE");

function runInline(program, args) {
  return spawnSync(process.execPath, ["-", ...args], {
    encoding: "utf8",
    input: program,
  });
}

function writeBackup(file, value = {}) {
  fs.writeFileSync(file, `${JSON.stringify({
    schemaVersion: 1,
    hadValue: true,
    value: "/Users/example/SwiftBar Plugins",
    ...value,
  })}\n`, { mode: 0o600 });
  fs.chmodSync(file, 0o600);
}

test("install and restore use the same fail-closed SwiftBar backup validator", () => {
  assert.equal(restoreValidator, installValidator);
  for (const required of [
    "O_NOFOLLOW", "O_NONBLOCK", "fstatSync", "stat.isFile()",
    "stat.uid !== process.getuid()", "stat.nlink !== 1", "stat.mode & 0o077",
    "stat.size > maxBytes", "Object.keys(saved).sort()",
  ]) {
    assert.ok(installValidator.includes(required), `Validator is missing ${required}.`);
  }
});

test("SwiftBar backup validator accepts only private bounded regular schema-valid JSON", (t) => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "swiftbar-backup-validator-"));
  t.after(() => fs.rmSync(temporary, { recursive: true, force: true }));

  const valid = path.join(temporary, "valid.json");
  writeBackup(valid);
  const accepted = runInline(installValidator, [valid]);
  assert.equal(accepted.status, 0, accepted.stderr);
  assert.deepEqual(
    JSON.parse(Buffer.from(accepted.stdout, "base64").toString("utf8")),
    { schemaVersion: 1, hadValue: true, value: "/Users/example/SwiftBar Plugins" });

  const publicFile = path.join(temporary, "public.json");
  writeBackup(publicFile);
  fs.chmodSync(publicFile, 0o644);
  assert.notEqual(runInline(installValidator, [publicFile]).status, 0);

  const corrupt = path.join(temporary, "corrupt.json");
  fs.writeFileSync(corrupt, "{not-json}\n", { mode: 0o600 });
  assert.notEqual(runInline(installValidator, [corrupt]).status, 0);

  const extraKey = path.join(temporary, "extra-key.json");
  writeBackup(extraKey, { unexpected: true });
  assert.notEqual(runInline(installValidator, [extraKey]).status, 0);

  const oversized = path.join(temporary, "oversized.json");
  fs.writeFileSync(oversized, "x".repeat(4097), { mode: 0o600 });
  assert.notEqual(runInline(installValidator, [oversized]).status, 0);

  const linked = path.join(temporary, "linked.json");
  fs.symlinkSync(valid, linked);
  assert.notEqual(runInline(installValidator, [linked]).status, 0);

  const hardLink = path.join(temporary, "hard-link.json");
  fs.linkSync(valid, hardLink);
  assert.notEqual(runInline(installValidator, [hardLink]).status, 0);
  fs.unlinkSync(hardLink);

  const directory = path.join(temporary, "directory.json");
  fs.mkdirSync(directory);
  assert.notEqual(runInline(installValidator, [directory]).status, 0);
});

test("SwiftBar backup creation is atomic, private, and no-clobber", (t) => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "swiftbar-backup-creator-"));
  t.after(() => fs.rmSync(temporary, { recursive: true, force: true }));

  const backup = path.join(temporary, "swiftbar-plugin-directory.json");
  const created = runInline(backupCreator, [backup, "true", "/Users/example/Old Plugins"]);
  assert.equal(created.status, 0, created.stderr);
  const stat = fs.lstatSync(backup);
  assert.ok(stat.isFile());
  assert.equal(stat.isSymbolicLink(), false);
  assert.equal(stat.mode & 0o777, 0o600);
  assert.equal(stat.nlink, 1);
  assert.deepEqual(JSON.parse(fs.readFileSync(backup, "utf8")), {
    schemaVersion: 1,
    hadValue: true,
    value: "/Users/example/Old Plugins",
  });

  const before = fs.readFileSync(backup);
  const clobber = runInline(backupCreator, [backup, "false", ""]);
  assert.notEqual(clobber.status, 0);
  assert.deepEqual(fs.readFileSync(backup), before);

  const tooLarge = path.join(temporary, "too-large.json");
  const rejected = runInline(backupCreator, [tooLarge, "true", "x".repeat(5000)]);
  assert.notEqual(rejected.status, 0);
  assert.equal(fs.existsSync(tooLarge), false);
  assert.deepEqual(
    fs.readdirSync(temporary).filter((name) => name.startsWith("too-large.json.")), []);
});
