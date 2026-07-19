import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const macosRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const repositoryRoot = path.resolve(macosRoot, "..");
const readText = (relativePath) => fs.readFile(path.join(repositoryRoot, relativePath), "utf8");
const removedPromoBrand = ["passion", "8"].join("");
const removedPromoAsset = ["sponsor-", removedPromoBrand, ".png"].join("");

const workflow = await readText(".github/workflows/ci.yml");
const actionReferences = [...workflow.matchAll(/^\s*-\s+uses:\s+([^\s#]+)/gm)].map((match) => match[1]);
assert.ok(actionReferences.length >= 4, "CI must declare the expected official actions in both jobs.");
for (const reference of actionReferences) {
  assert.match(reference, /^actions\/[a-z0-9_-]+@[0-9a-f]{40}$/,
    `Action references must use an official actions/* repository and a full commit SHA: ${reference}`);
}
assert.ok(actionReferences.some((reference) => reference.startsWith("actions/checkout@")));
assert.ok(actionReferences.some((reference) => reference.startsWith("actions/setup-node@")));
assert.equal(actionReferences.filter((reference) => reference.startsWith("actions/checkout@")).length, 2,
  "Both CI jobs must perform an explicit checkout.");
assert.equal([...workflow.matchAll(/persist-credentials:\s+false\b/g)].length, 2,
  "Checkout credentials must not persist in either CI worktree.");
assert.match(workflow, /macos-regressions:\n\s+runs-on:\s+macos-latest\b/,
  "CI must run the full regression suite on a macOS runner.");
assert.match(workflow,
  /NODE="\$\(command -v node\)" \.\/macos\/tests\/run-tests\.sh/,
  "The macOS regression job must explicitly pass setup-node's Node.js to the test runner.");

for (const relativePath of [
  "macos/scripts/build-release.sh",
  "macos/scripts/build-client-release.sh",
]) {
  const source = await readText(relativePath);
  assert.match(source,
    /RELEASE_SOURCE_PATHS=\([\s\S]*macos docs\/CODEX-1907\.md NOTICE\.md README\.md \.gitignore[\s\S]*\.github\/workflows\/ci\.yml[\s\S]*\)/,
    `${relativePath} must use the reviewed release-source allowlist.`);
  assert.match(source, /archive --format=tar HEAD --/,
    `${relativePath} must export files from Git rather than the working directory.`);
  assert.match(source, /"\$SOURCE_MACOS\/tests\/run-tests\.sh"/,
    `${relativePath} must execute the tests exported from the reviewed commit.`);
  assert.doesNotMatch(source, /"\$ROOT\/tests\/run-tests\.sh"/,
    `${relativePath} must not execute ambient, possibly untracked test files.`);
  assert.match(source, /\/bin\/cp -R "\$SOURCE_MACOS\/\."/,
    `${relativePath} must copy the Git-exported source tree into the package.`);
  assert.doesNotMatch(source, /\/bin\/cp -R "\$ROOT\/\."/,
    `${relativePath} must not copy the ambient working tree into the package.`);
  assert.match(source, /diff --quiet --exit-code[\s\S]*diff --cached --quiet --exit-code/,
    `${relativePath} must reject tracked worktree or index drift.`);
  assert.match(source, /ls-tree -r HEAD[\s\S]*\^\(120000\|160000\)/,
    `${relativePath} must reject symlinks and submodules in the export allowlist.`);
  assert.doesNotMatch(source, /\brsync\b/,
    `${relativePath} must not copy ambient untracked or ignored files.`);
}

const menuBarInstaller = await readText("macos/scripts/install-menubar-macos.sh");
const menuBarLauncher = await readText("macos/Install Menu Bar.command");
assert.match(menuBarInstaller, /INSTALL_SWIFTBAR="false"/,
  "Homebrew installation must be disabled by default.");
assert.match(menuBarInstaller, /--install-swiftbar-with-brew/,
  "Homebrew installation must require an explicit opt-in flag.");
assert.match(menuBarInstaller, /\/opt\/homebrew\/bin\/brew[\s\S]*\/usr\/local\/bin\/brew/,
  "The installer must not resolve brew from an attacker-controlled PATH.");
assert.match(menuBarInstaller, /CFBundleIdentifier[\s\S]*com\.ameba\.SwiftBar/,
  "The installed app's bundle identity must be checked.");
assert.match(menuBarInstaller, /EXPECTED_SWIFTBAR_TEAM_ID="X93LWC49WV"/,
  "The official SwiftBar developer TeamIdentifier must be pinned.");
assert.match(menuBarInstaller, /codesign --verify --deep --strict/,
  "The installed app's macOS signature must be checked.");
assert.match(menuBarInstaller,
  /codesign --verify --strict[\s\\]*\n\s+--requirements "\$SWIFTBAR_DESIGNATED_REQUIREMENT"/,
  "SwiftBar must satisfy the pinned official designated requirement.");
assert.match(menuBarInstaller, /spctl --assess --type execute/,
  "The installed app must pass macOS Gatekeeper assessment.");
assert.doesNotMatch(menuBarInstaller, /command\s+-v\s+brew|(^|\n)\s*brew\s+install\b/,
  "The installer must not invoke an unverified brew resolved from PATH.");
assert.match(menuBarLauncher, /install-menubar-macos\.sh --no-brew/,
  "The double-click launcher must permanently opt out of package-manager execution.");

const menuBarPlugin = await readText("macos/menubar/codex_dream_skin.10s.sh");
const restoreScript = await readText("macos/scripts/restore-dream-skin-macos.sh");
assert.match(menuBarPlugin, /恢复官方外观（保留工具）/,
  "The appearance restore menu item must disclose that tooling remains installed.");
assert.doesNotMatch(menuBarPlugin, /echo "完全恢复 \|/,
  "The appearance-only menu action must not claim to perform a complete restore.");
const uninstallPreflight = restoreScript.indexOf('if [ "$UNINSTALL" = "true" ] \\\n  && { [ -e "$PRIOR_SWIFTBAR_PLUGIN_PATH" ]');
assert.ok(uninstallPreflight >= 0 &&
  uninstallPreflight < restoreScript.indexOf("stop_recorded_controller"),
"An unsafe SwiftBar backup must abort uninstall before Codex lifecycle or appearance changes.");

for (const relativePath of ["README.md", "macos/README.md", "macos/SKILL.md"]) {
  const source = await readText(relativePath);
  assert.match(source, /restore-dream-skin-macos\.sh[\s\S]{0,120}--uninstall/,
    `${relativePath} must document the explicit full-uninstall command.`);
  assert.match(source, /SwiftBar[\s\S]{0,400}(私有主题|private themes)/i,
    `${relativePath} must distinguish retained menu tooling and private themes from uninstall.`);
}

const themeFiles = ["macos/assets/theme.json"];
for (const entry of await fs.readdir(path.join(macosRoot, "presets"), { withFileTypes: true })) {
  if (entry.isDirectory()) themeFiles.push(`macos/presets/${entry.name}/theme.json`);
}
for (const relativePath of themeFiles) {
  const source = await readText(relativePath);
  JSON.parse(source);
  assert.ok(!source.toLowerCase().includes(removedPromoBrand) &&
    !/register\?aff=|"promo(?:Title|Sub|Url)"/i.test(source),
    `${relativePath} must not include third-party promotional links.`);
}
const presetGenerator = await readText("macos/presets/generate-presets.mjs");
assert.ok(!presetGenerator.toLowerCase().includes(removedPromoBrand) &&
  !/register\?aff=|\.\.\.PROMO/i.test(presetGenerator),
  "Regenerating presets must not restore third-party promotion.");

const listedFiles = spawnSync("git", [
  "-C", repositoryRoot, "ls-files", "-z", "--cached",
], { encoding: "buffer" });
let reviewedFiles;
if (listedFiles.status === 0) {
  reviewedFiles = listedFiles.stdout.toString("utf8").split("\0").filter(Boolean);
} else {
  reviewedFiles = [];
  const visit = async (directory, prefix = "") => {
    for (const entry of await fs.readdir(directory, { withFileTypes: true })) {
      if (entry.name === ".git") continue;
      const relativePath = path.join(prefix, entry.name);
      const absolutePath = path.join(directory, entry.name);
      if (entry.isDirectory()) await visit(absolutePath, relativePath);
      else reviewedFiles.push(relativePath);
    }
  };
  await visit(repositoryRoot);
  assert.ok(reviewedFiles.length > 0,
    "The reviewed Git archive must contain its explicit release-source allowlist.");
}
for (const relativePath of reviewedFiles) {
  const file = path.resolve(repositoryRoot, relativePath);
  assert.ok(file.startsWith(`${repositoryRoot}${path.sep}`), `Git returned an unsafe path: ${relativePath}`);
  const fileStat = await fs.lstat(file);
  const contents = fileStat.isSymbolicLink() ? await fs.readlink(file) : await fs.readFile(file);
  const source = contents.toString("utf8").toLowerCase();
  assert.ok(!source.includes(removedPromoBrand) && !source.includes(removedPromoAsset),
    `Removed sponsor branding must not reappear anywhere in the repository: ${relativePath}`);
}

const hero = await fs.readFile(path.join(macosRoot, "assets", "portal-hero.png"));
const heroSha256 = crypto.createHash("sha256").update(hero).digest("hex");
const provenance = await readText("macos/references/asset-provenance.md");
assert.ok(provenance.includes(`SHA-256: \`${heroSha256}\``),
  "The documented hero hash must match the committed asset.");
assert.doesNotMatch(provenance, /https?:\/\//i,
  "Asset provenance must not cite an unverified external service endpoint.");
assert.match(provenance, /cannot be independently verified/,
  "Unknown creation history must be disclosed instead of guessed.");

const gitignore = await readText(".gitignore");
for (const pattern of [
  ".env", ".env.*", "*.pem", "*.key", "*.p12", "*.pfx", "*.keychain-db",
  "id_rsa*", "id_ed25519*", "credentials*.json", "service-account*.json",
]) {
  assert.ok(gitignore.split(/\r?\n/).includes(pattern), `.gitignore is missing sensitive pattern: ${pattern}`);
}

console.log("PASS: release, CI, installer, promotion, provenance, and secret-ignore policies are enforced.");
