import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const injectorSource = await fs.readFile(path.join(root, "scripts", "injector.mjs"), "utf8");
const verifySource = await fs.readFile(path.join(root, "scripts", "verify-dream-skin-macos.sh"), "utf8");
assert.doesNotMatch(injectorSource, /captureScreenshot|--matrix-dir|--lifecycle-smoke|--screenshot/,
  "The live injector must not expose renderer capture or legacy acceptance CLI modes.");
const managedStart = injectorSource.indexOf("export function createManagedSkinRuntime");
const probeAt = injectorSource.indexOf("const probe = await waitForCodexProbe(session,", managedStart);
const applyAt = injectorSource.indexOf("await applyToSession(session, current.payload)", probeAt);
assert.ok(managedStart >= 0 && probeAt > managedStart && applyAt > probeAt,
  "Managed injection must prove the Codex DOM before evaluating the theme payload.");
assert.doesNotMatch(verifySource, /--matrix-dir|--lifecycle-smoke|--screenshot/,
  "The installed verifier must remain metadata-only.");

console.log("PASS: the managed injector verifies the Codex DOM before applying a metadata-only payload.");
