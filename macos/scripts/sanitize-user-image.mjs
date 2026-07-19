#!/usr/bin/env node

import { execFile as execFileCallback } from "node:child_process";
import { constants as fsConstants } from "node:fs";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";

const execFile = promisify(execFileCallback);
const scriptPath = fileURLToPath(import.meta.url);
const MAX_SOURCE_BYTES = 50 * 1024 * 1024;
const MAX_OUTPUT_BYTES = 16 * 1024 * 1024;
const OPEN_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0);
const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const SAFE_PNG_CHUNKS = new Set(["IHDR", "PLTE", "IDAT", "IEND", "tRNS"]);

const CRC_TABLE = new Uint32Array(256);
for (let index = 0; index < CRC_TABLE.length; index += 1) {
  let value = index;
  for (let bit = 0; bit < 8; bit += 1) {
    value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
  }
  CRC_TABLE[index] = value >>> 0;
}

function crc32(bytes) {
  let value = 0xffffffff;
  for (const byte of bytes) value = CRC_TABLE[(value ^ byte) & 0xff] ^ (value >>> 8);
  return (value ^ 0xffffffff) >>> 0;
}

function asBuffer(value) {
  return Buffer.isBuffer(value) ? value : Buffer.from(value);
}

export function sanitizeJpeg(value) {
  const input = asBuffer(value);
  if (input.length < 4 || input[0] !== 0xff || input[1] !== 0xd8) {
    throw new Error("Image is not a JPEG.");
  }

  const chunks = [input.subarray(0, 2)];
  let offset = 2;
  let inScan = false;
  let scanStart = offset;
  let sawScan = false;
  let sawEnd = false;

  while (offset < input.length) {
    if (inScan) {
      const markerStart = input.indexOf(0xff, offset);
      if (markerStart < 0) throw new Error("JPEG scan is missing an end marker.");
      let codeOffset = markerStart + 1;
      while (codeOffset < input.length && input[codeOffset] === 0xff) codeOffset += 1;
      if (codeOffset >= input.length) throw new Error("JPEG marker is truncated.");
      const code = input[codeOffset];
      if (code === 0x00 || (code >= 0xd0 && code <= 0xd7)) {
        offset = codeOffset + 1;
        continue;
      }
      chunks.push(input.subarray(scanStart, markerStart));
      offset = markerStart;
      inScan = false;
      continue;
    }

    if (input[offset] !== 0xff) throw new Error("JPEG marker stream is malformed.");
    const markerStart = offset;
    let codeOffset = markerStart + 1;
    while (codeOffset < input.length && input[codeOffset] === 0xff) codeOffset += 1;
    if (codeOffset >= input.length) throw new Error("JPEG marker is truncated.");
    const code = input[codeOffset];
    const markerEnd = codeOffset + 1;

    if (code === 0xd9) {
      chunks.push(input.subarray(markerStart, markerEnd));
      sawEnd = true;
      offset = markerEnd;
      break;
    }
    if (code === 0x01 || (code >= 0xd0 && code <= 0xd7)) {
      chunks.push(input.subarray(markerStart, markerEnd));
      offset = markerEnd;
      continue;
    }
    if (code === 0x00 || markerEnd + 2 > input.length) {
      throw new Error("JPEG segment header is malformed.");
    }

    const length = input.readUInt16BE(markerEnd);
    const segmentEnd = markerEnd + length;
    if (length < 2 || segmentEnd > input.length) throw new Error("JPEG segment is truncated.");
    const appOrComment = (code >= 0xe0 && code <= 0xef) || code === 0xfe;
    if (!appOrComment) chunks.push(input.subarray(markerStart, segmentEnd));
    offset = segmentEnd;
    if (code === 0xda) {
      sawScan = true;
      inScan = true;
      scanStart = offset;
    }
  }

  if (!sawScan || !sawEnd || offset !== input.length) {
    throw new Error("JPEG is incomplete or has trailing data.");
  }
  return Buffer.concat(chunks);
}

export function sanitizePng(value) {
  const input = asBuffer(value);
  if (input.length < PNG_SIGNATURE.length ||
      !input.subarray(0, PNG_SIGNATURE.length).equals(PNG_SIGNATURE)) {
    throw new Error("Image is not a PNG.");
  }

  const chunks = [PNG_SIGNATURE];
  let offset = PNG_SIGNATURE.length;
  let chunkIndex = 0;
  let sawHeader = false;
  let sawImageData = false;
  let sawEnd = false;

  while (offset < input.length) {
    if (offset + 12 > input.length) throw new Error("PNG chunk header is truncated.");
    const length = input.readUInt32BE(offset);
    const typeOffset = offset + 4;
    const dataOffset = typeOffset + 4;
    const dataEnd = dataOffset + length;
    const chunkEnd = dataEnd + 4;
    if (dataEnd < dataOffset || chunkEnd > input.length) throw new Error("PNG chunk is truncated.");
    const type = input.toString("ascii", typeOffset, dataOffset);
    if (!/^[A-Za-z]{4}$/.test(type)) throw new Error("PNG chunk type is invalid.");
    const expectedCrc = input.readUInt32BE(dataEnd);
    const actualCrc = crc32(input.subarray(typeOffset, dataEnd));
    if (expectedCrc !== actualCrc) throw new Error(`PNG ${type} chunk checksum is invalid.`);

    if (chunkIndex === 0 && (type !== "IHDR" || length !== 13)) {
      throw new Error("PNG must begin with a 13-byte IHDR chunk.");
    }
    if (type === "IHDR") {
      if (sawHeader || chunkIndex !== 0) throw new Error("PNG contains duplicate or misplaced IHDR data.");
      sawHeader = true;
    } else if (type === "IDAT") {
      if (!sawHeader || sawEnd) throw new Error("PNG IDAT data is misplaced.");
      sawImageData = true;
    } else if (type === "IEND") {
      if (length !== 0 || !sawImageData || sawEnd) throw new Error("PNG IEND data is invalid.");
      sawEnd = true;
    } else if ((type.charCodeAt(0) & 0x20) === 0 && !SAFE_PNG_CHUNKS.has(type)) {
      throw new Error(`Unsupported critical PNG chunk: ${type}.`);
    }

    if (SAFE_PNG_CHUNKS.has(type)) chunks.push(input.subarray(offset, chunkEnd));
    offset = chunkEnd;
    chunkIndex += 1;
    if (type === "IEND") break;
  }

  if (!sawHeader || !sawImageData || !sawEnd || offset !== input.length) {
    throw new Error("PNG is incomplete or has trailing data.");
  }
  return Buffer.concat(chunks);
}

function sameStableFile(left, right) {
  return left.isFile() && right.isFile() && left.dev === right.dev && left.ino === right.ino &&
    left.size === right.size && left.mtimeMs === right.mtimeMs && left.ctimeMs === right.ctimeMs;
}

async function readStableInput(inputPath) {
  let handle;
  try {
    handle = await fs.open(inputPath, OPEN_FLAGS);
  } catch (error) {
    if (error.code === "ELOOP") throw new Error("Input image must not be a symbolic link.");
    throw error;
  }
  try {
    const before = await handle.stat();
    if (!before.isFile() || before.size < 1 || before.size > MAX_SOURCE_BYTES) {
      throw new Error("Input image must be a non-empty regular file no larger than 50 MB.");
    }
    const bytes = await handle.readFile();
    const after = await handle.stat();
    if (!sameStableFile(before, after)) throw new Error("Input image changed while it was being read.");
    return bytes;
  } finally {
    await handle.close();
  }
}

function normalizedExtension(value) {
  const extension = String(value || "").toLowerCase();
  return /^\.[a-z0-9]{1,8}$/.test(extension) ? extension : ".img";
}

function validateReencodeOptions({ format, maxDimension, quality }) {
  if (format !== "jpeg" && format !== "png") throw new Error("Output format must be jpeg or png.");
  if (maxDimension !== undefined &&
      (!Number.isSafeInteger(maxDimension) || maxDimension < 1 || maxDimension > 16384)) {
    throw new Error("Maximum dimension must be an integer from 1 to 16384.");
  }
  if (quality !== undefined &&
      (format !== "jpeg" || !Number.isSafeInteger(quality) || quality < 1 || quality > 100)) {
    throw new Error("JPEG quality must be an integer from 1 to 100.");
  }
}

export async function reencodeAndSanitizeBytes(value, {
  format,
  inputExtension = ".img",
  maxDimension,
  quality,
} = {}) {
  validateReencodeOptions({ format, maxDimension, quality });
  const input = asBuffer(value);
  if (input.length < 1 || input.length > MAX_SOURCE_BYTES) {
    throw new Error("Input image must be non-empty and no larger than 50 MB.");
  }

  const temporaryRoot = await fs.mkdtemp(path.join(os.tmpdir(), "codex-dream-skin-image-"));
  await fs.chmod(temporaryRoot, 0o700);
  const sourcePath = path.join(temporaryRoot, `source${normalizedExtension(inputExtension)}`);
  const convertedPath = path.join(temporaryRoot, format === "jpeg" ? "converted.jpg" : "converted.png");
  try {
    await fs.writeFile(sourcePath, input, { flag: "wx", mode: 0o600 });
    const args = ["-s", "format", format];
    if (quality !== undefined) args.push("-s", "formatOptions", String(quality));
    if (maxDimension !== undefined) args.push("-Z", String(maxDimension));
    args.push(sourcePath, "--out", convertedPath);
    await execFile("/usr/bin/sips", args, { timeout: 120000, maxBuffer: 1024 * 1024 });
    const converted = await readStableInput(convertedPath);
    const sanitized = format === "jpeg" ? sanitizeJpeg(converted) : sanitizePng(converted);
    if (sanitized.length < 1 || sanitized.length > MAX_OUTPUT_BYTES) {
      throw new Error("Prepared image must be non-empty and no larger than 16 MB.");
    }
    return sanitized;
  } finally {
    await fs.rm(temporaryRoot, { recursive: true, force: true });
  }
}

export async function reencodeAndSanitizeFile(inputPath, outputPath, options) {
  const input = await readStableInput(inputPath);
  const sanitized = await reencodeAndSanitizeBytes(input, {
    ...options,
    inputExtension: path.extname(inputPath),
  });
  await fs.mkdir(path.dirname(outputPath), { recursive: true, mode: 0o700 });
  let created = false;
  try {
    await fs.writeFile(outputPath, sanitized, { flag: "wx", mode: 0o600 });
    created = true;
    await fs.chmod(outputPath, 0o600);
  } catch (error) {
    if (created) await fs.rm(outputPath, { force: true }).catch(() => {});
    throw error;
  }
  return { bytes: sanitized.length, format: options.format };
}

function parseCli(argv) {
  const options = {};
  for (let index = 0; index < argv.length; index += 2) {
    const key = argv[index];
    const value = argv[index + 1];
    if (!key?.startsWith("--") || value === undefined) throw new Error(`Invalid argument: ${key || ""}`);
    if (Object.hasOwn(options, key)) throw new Error(`Duplicate argument: ${key}`);
    options[key] = value;
  }
  if (!options["--input"] || !options["--output"] || !options["--format"]) {
    throw new Error("Usage: sanitize-user-image.mjs --input file --output file --format jpeg|png");
  }
  return {
    inputPath: path.resolve(options["--input"]),
    outputPath: path.resolve(options["--output"]),
    reencode: {
      format: options["--format"],
      maxDimension: options["--max-dimension"] === undefined
        ? undefined : Number(options["--max-dimension"]),
      quality: options["--quality"] === undefined ? undefined : Number(options["--quality"]),
    },
  };
}

if (path.resolve(process.argv[1] || "") === path.resolve(scriptPath)) {
  try {
    const cli = parseCli(process.argv.slice(2));
    const result = await reencodeAndSanitizeFile(cli.inputPath, cli.outputPath, cli.reencode);
    process.stdout.write(`${JSON.stringify({ pass: true, ...result })}\n`);
  } catch (error) {
    console.error(`[dream-skin] Image sanitization failed: ${error.message}`);
    process.exitCode = 1;
  }
}
