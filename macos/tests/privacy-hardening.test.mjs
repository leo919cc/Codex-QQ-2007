import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { deflateSync } from "node:zlib";
import { sanitizeJpeg, sanitizePng } from "../scripts/sanitize-user-image.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const macosRoot = path.resolve(here, "..");
const injector = await fs.readFile(path.join(macosRoot, "scripts/injector.mjs"), "utf8");
const verifier = await fs.readFile(path.join(macosRoot, "scripts/verify-dream-skin-macos.sh"), "utf8");
const launcher = await fs.readFile(path.join(macosRoot, "Verify Codex Dream Skin.command"), "utf8");
const imageLoader = await fs.readFile(path.join(macosRoot, "scripts/load-image-theme-macos.sh"), "utf8");
const customizer = await fs.readFile(path.join(macosRoot, "scripts/customize-theme-macos.sh"), "utf8");
const personalizeShell = await fs.readFile(
  path.join(macosRoot, "scripts/personalize-codex-2007-macos.sh"), "utf8",
);
const personalization = await fs.readFile(
  path.join(macosRoot, "scripts/codex-2007-personalization.mjs"), "utf8",
);
const imageSanitizer = await fs.readFile(
  path.join(macosRoot, "scripts/sanitize-user-image.mjs"), "utf8",
);

const safeSummaryStart = injector.indexOf("schemaVersion: 1,\n      privacySafe: true");
const safeSummaryEnd = injector.indexOf("\n    };", safeSummaryStart);
assert.ok(safeSummaryStart >= 0 && safeSummaryEnd > safeSummaryStart,
  "Live verification must return an explicit privacy-safe summary.");
const safeSummary = injector.slice(safeSummaryStart, safeSummaryEnd);
for (const forbidden of [
  "profileText", "titleText", "nativeTaskTitleText", "nativeProjectLabel",
  "composerDraftText", "composerModelText", "friendText", "toolbarLabels",
  "conversationLegibilityText",
]) {
  assert.equal(safeSummary.includes(forbidden), false,
    `Verification JSON must not expose renderer text through ${forbidden}.`);
}
assert.match(injector, /export function createManagedSkinRuntime/,
  "Live verification must remain inside the controller-managed pipe runtime.");
assert.doesNotMatch(injector, /targetId:\s*target\.id|title:\s*target\.title|url:\s*target\.url/,
  "Verification JSON must not persist CDP target identifiers, titles, or URLs.");
assert.doesNotMatch(injector, /title:\s*document\.title|href:\s*location\.href/,
  "Renderer probes must not return document titles or routes.");

for (const [name, source] of [
  ["injector", injector],
  ["verifier", verifier],
  ["double-click verifier", launcher],
]) {
  assert.doesNotMatch(source, /Page\.captureScreenshot|screenshot|unsafeRaw|--matrix-dir|--lifecycle-smoke/i,
    `${name} must not expose any renderer-capture or legacy evidence interface.`);
}
assert.match(verifier, /exec "\$SCRIPT_DIR\/doctor-macos\.sh" --require-live/,
  "Verification must consume only the controller's metadata-only state.");

for (const [name, source, format] of [
  ["image loader", imageLoader, "jpeg"],
  ["theme customizer", customizer, "jpeg"],
  ["personalization wrapper", personalizeShell, "png"],
]) {
  assert.match(source, new RegExp(`sanitize-user-image\\.mjs[\\s\\S]{0,180}--format ${format}`),
    `${name} must re-encode and sanitize every user image.`);
}
assert.doesNotMatch(imageLoader, /\/bin\/cp -f "\$IMAGE"|dest_lib_img/,
  "Image import must not retain a byte-for-byte copy of an external original.");
assert.match(personalization, /reencodeAndSanitizeBytes\(bytes,[\s\S]{0,120}format: "png"/,
  "Direct personalization calls must independently re-encode and sanitize PNG assets.");
assert.match(imageSanitizer, /execFile\("\/usr\/bin\/sips", args/,
  "The shared sanitizer must decode and re-encode image pixels before metadata filtering.");
assert.match(imageSanitizer, /appOrComment = \(code >= 0xe0 && code <= 0xef\) \|\| code === 0xfe/,
  "The JPEG sanitizer must remove every APP segment and comment.");
assert.match(imageSanitizer, /SAFE_PNG_CHUNKS = new Set\(\["IHDR", "PLTE", "IDAT", "IEND", "tRNS"\]\)/,
  "The PNG sanitizer must retain only pixel-structure and transparency chunks.");
assert.match(imageSanitizer, /writeFile\(outputPath, sanitized, \{ flag: "wx", mode: 0o600 \}\)/,
  "Sanitized image output must use exclusive private-file creation.");
assert.match(imageLoader, /chmod 700 "\$IMAGES_DIR" "\$THEMES_ROOT" "\$THEME_DIR"/,
  "Theme storage directories must be private.");
assert.match(imageLoader, /chmod 600 "\$THEME_DIR\/\$image_name" "\$THEME_DIR\/theme\.json"/,
  "Active image and theme metadata must be private files.");

const segment = (marker, payload) => {
  const length = Buffer.alloc(2);
  length.writeUInt16BE(payload.length + 2);
  return Buffer.concat([Buffer.from([0xff, marker]), length, payload]);
};
const fixture = Buffer.concat([
  Buffer.from([0xff, 0xd8]),
  segment(0xe0, Buffer.from("JFIF\0public")),
  segment(0xe1, Buffer.from("Exif\0\0GPS PRIVATE LOCATION")),
  segment(0xe2, Buffer.from("XMP PRIVATE PROFILE")),
  segment(0xfe, Buffer.from("PRIVATE COMMENT")),
  segment(0xdb, Buffer.from([0x00, 0x01, 0x02])),
  segment(0xda, Buffer.from([0x01, 0x01, 0x00, 0x00, 0x3f, 0x00])),
  Buffer.from([0x11, 0xff, 0x00, 0xe1, 0x22, 0xff, 0xd0, 0x33]),
  segment(0xe1, Buffer.from("Exif metadata after scan")),
  Buffer.from([0xff, 0xd9]),
]);
const sanitizedJpeg = sanitizeJpeg(fixture);
assert.equal(sanitizedJpeg.includes(Buffer.from("PRIVATE")), false,
  "Sanitized JPEG must not retain metadata payloads.");
assert.equal(sanitizedJpeg.includes(Buffer.from("JFIF\0public")), false,
  "Sanitized JPEG must remove APP0 as well as EXIF/XMP APP segments.");
assert.equal(sanitizedJpeg.includes(Buffer.from([0x11, 0xff, 0x00, 0xe1, 0x22])), true,
  "Sanitized JPEG must preserve escaped entropy-coded image bytes.");

const crcTable = new Uint32Array(256);
for (let index = 0; index < crcTable.length; index += 1) {
  let value = index;
  for (let bit = 0; bit < 8; bit += 1) {
    value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
  }
  crcTable[index] = value >>> 0;
}
const pngCrc = (bytes) => {
  let value = 0xffffffff;
  for (const byte of bytes) value = crcTable[(value ^ byte) & 0xff] ^ (value >>> 8);
  return (value ^ 0xffffffff) >>> 0;
};
const pngChunk = (type, data) => {
  const typeBytes = Buffer.from(type, "ascii");
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32BE(pngCrc(Buffer.concat([typeBytes, data])));
  return Buffer.concat([length, typeBytes, data, checksum]);
};
const header = Buffer.alloc(13);
header.writeUInt32BE(1, 0);
header.writeUInt32BE(1, 4);
header.set([8, 6, 0, 0, 0], 8);
const pngFixture = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  pngChunk("IHDR", header),
  pngChunk("tEXt", Buffer.from("Comment\0PRIVATE PROFILE")),
  pngChunk("iTXt", Buffer.from("XML:com.adobe.xmp\0PRIVATE XMP GPS")),
  pngChunk("eXIf", Buffer.from("PRIVATE EXIF LOCATION")),
  pngChunk("iCCP", Buffer.from("PRIVATE COLOR PROFILE")),
  pngChunk("IDAT", deflateSync(Buffer.from([0, 255, 0, 0, 255]))),
  pngChunk("IEND", Buffer.alloc(0)),
]);
const sanitizedPng = sanitizePng(pngFixture);
assert.equal(sanitizedPng.includes(Buffer.from("PRIVATE")), false,
  "Sanitized PNG must remove text, EXIF, XMP, and profile metadata.");
const pngTypes = [];
for (let offset = 8; offset < sanitizedPng.length;) {
  const length = sanitizedPng.readUInt32BE(offset);
  pngTypes.push(sanitizedPng.toString("ascii", offset + 4, offset + 8));
  offset += 12 + length;
}
assert.deepEqual(pngTypes, ["IHDR", "IDAT", "IEND"],
  "Sanitized PNG must contain only the safe structural chunks present in the source.");

console.log("PASS: verification state and imported images use privacy-safe defaults without renderer captures.");
