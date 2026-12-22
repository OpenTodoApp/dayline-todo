// A browser-compatible OpenTodo e2ee client for scripts/qa/encrypted_loopback.py.
//
// It uses only standard WebCrypto (globalThis.crypto.subtle and getRandomValues), the same
// calls a browser makes: PBKDF2-SHA256 over the NFC passphrase, AES-KW unwrap of the account
// key, AES-256-GCM with the field binding as additional data. No Node crypto module, no
// network, no files: requests arrive as JSON on stdin and answers leave as JSON on stdout.
// Only synthetic inputs are expected. Plaintext is never printed.
//
//   node encrypted_loopback_webcrypto.mjs selftest <e2ee.json> <record.json>
//   node encrypted_loopback_webcrypto.mjs seal   < {record, passphrase, ops}
//   node encrypted_loopback_webcrypto.mjs open   < {record, passphrase, entityId, expected, ops}

import { readFileSync } from "node:fs";

const subtle = globalThis.crypto?.subtle;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const MAX_TS = 9007199254740991;

function fail(message) {
  throw new Error(message);
}

// OpenTodo's unpadded base64url. Alternate spellings are refused, as in Dayline.
function fromBase64(text) {
  if (typeof text !== "string" || !/^[A-Za-z0-9_-]*$/.test(text) || text.length % 4 === 1) {
    fail("malformed base64url");
  }
  const bytes = Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  if (toBase64(bytes) !== text) fail("non-canonical base64url");
  return bytes;
}

function toBase64(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function concat(...parts) {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function stampOf(ts) {
  if (!Number.isSafeInteger(ts) || ts < 1 || ts > MAX_TS) fail("invalid timestamp");
  const stamp = new Uint8Array(8);
  new DataView(stamp.buffer).setBigInt64(0, BigInt(ts));
  return stamp;
}

function binding(op, stamp) {
  const parts = [op.entity, op.entityId, op.field];
  if (!parts.every((part) => typeof part === "string" && part.length > 0 && !part.includes("\0"))) {
    fail("invalid binding");
  }
  const fields = parts.join("\0");
  return stamp ? concat(encoder.encode(`opentodo/e2ee/v2\0${fields}\0`), stamp) : encoder.encode(fields);
}

async function accountKey(record, passphrase, extractable = false) {
  if (record.kdf !== 1 || !Number.isInteger(record.iterations) || record.iterations < 600000
      || record.iterations > 10000000) {
    fail("unsupported key record");
  }
  const salt = fromBase64(record.salt);
  const wrapped = fromBase64(record.wrappedByPassphrase);
  if (salt.length !== 16 || wrapped.length !== 40) fail("malformed key record");
  const base = await subtle.importKey(
    "raw", encoder.encode(passphrase.normalize("NFC")), "PBKDF2", false, ["deriveKey"]);
  const wrapping = await subtle.deriveKey(
    { name: "PBKDF2", hash: "SHA-256", salt, iterations: record.iterations },
    base, { name: "AES-KW", length: 256 }, false, ["unwrapKey"]);
  return subtle.unwrapKey(
    "raw", wrapped, wrapping, "AES-KW", { name: "AES-GCM", length: 256 }, extractable, ["encrypt", "decrypt"]);
}

async function seal(key, text, op, format, iv = crypto.getRandomValues(new Uint8Array(12))) {
  if (typeof text !== "string" || text.startsWith("enc:")) fail("refusing to seal an envelope or non-text");
  const stamp = format === "v2" ? stampOf(op.ts) : null;
  if (format !== "v1" && format !== "v2") fail("unknown format");
  const sealed = new Uint8Array(await subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: binding(op, stamp), tagLength: 128 }, key, encoder.encode(text)));
  return `enc:${format}:${toBase64(stamp ? concat(stamp, iv, sealed) : concat(iv, sealed))}`;
}

async function open(key, envelope, op) {
  const v2 = typeof envelope === "string" && envelope.startsWith("enc:v2:");
  if (!v2 && !(typeof envelope === "string" && envelope.startsWith("enc:v1:"))) fail("unsupported envelope");
  const body = fromBase64(envelope.slice(7));
  if (body.length < (v2 ? 36 : 28)) fail("short envelope");
  const stamp = v2 ? body.slice(0, 8) : null;
  const rest = v2 ? body.slice(8) : body;
  if (stamp) {
    const time = new DataView(stamp.buffer, stamp.byteOffset, 8).getBigInt64(0);
    if (time < 1n || time > BigInt(MAX_TS) || time !== BigInt(op.ts)) fail("timestamp mismatch");
  }
  const plain = await subtle.decrypt(
    { name: "AES-GCM", iv: rest.slice(0, 12), additionalData: binding(op, stamp), tagLength: 128 },
    key, rest.slice(12));
  return decoder.decode(plain);
}

function hex(text) {
  return Uint8Array.from(text.match(/../g), (pair) => parseInt(pair, 16));
}

async function selftest(vectorsPath, recordPath) {
  const vectors = JSON.parse(readFileSync(vectorsPath, "utf8"));
  let checked = 0;
  for (const [list, format] of [[vectors.content, "v1"], [vectors.contentV2, "v2"]]) {
    for (const item of list) {
      const key = await subtle.importKey("raw", hex(item.key), "AES-GCM", false, ["encrypt", "decrypt"]);
      const op = { ...item, ts: item.stamp ?? item.ts ?? 1 };
      if (await open(key, item.value, op) !== item.plaintext) fail("vector did not open");
      // The fixed upstream nonce must reproduce the exact upstream envelope.
      if (await seal(key, item.plaintext, op, format, hex(item.nonce)) !== item.value) fail("vector mismatch");
      checked += 1;
    }
  }
  for (const item of vectors.refusedV2) {
    const key = await subtle.importKey("raw", hex(item.key), "AES-GCM", false, ["decrypt"]);
    const refused = await open(key, item.value, { ...item, ts: item.stamp ?? item.ts ?? 1 }).then(() => false, () => true);
    if (!refused) fail(`accepted refused vector: ${item.name}`);
    checked += 1;
  }
  // The public synthetic record wraps bytes 64..95 under NFC("Dayline café 🔏").
  const record = JSON.parse(readFileSync(recordPath, "utf8"));
  const key = await accountKey(record, "Dayline café 🔏", true);
  const raw = new Uint8Array(await subtle.exportKey("raw", key));
  if (raw.length !== 32 || raw.some((byte, index) => byte !== 64 + index)) fail("record unwrapped a different key");
  const wrong = await accountKey(record, "wrong").then(() => false, () => true);
  if (!wrong) fail("wrong passphrase unwrapped the record");
  const op = { entity: "task", entityId: "self-test", field: "title", ts: 1764000000000 };
  for (const format of ["v1", "v2"]) {
    const first = await seal(key, "Synthetic self-test", op, format);
    if (first === await seal(key, "Synthetic self-test", op, format)) fail("nonce reused");
    if (await open(key, first, op) !== "Synthetic self-test") fail("round trip failed");
    const moved = await open(key, first, { ...op, field: "description" }).then(() => false, () => true);
    if (!moved) fail("envelope opened under another field");
  }
  return { checked: checked + 1 };
}

async function sealRequest(request) {
  const key = await accountKey(request.record, request.passphrase);
  const ops = [];
  for (const { seal: format, ...op } of request.ops) {
    ops.push(format ? { ...op, value: await seal(key, op.value, op, format) } : op);
  }
  return { ops };
}

// Every envelope of the entity must open. The newest op of each expected field must
// carry the expected text.
async function openRequest(request) {
  const key = await accountKey(request.record, request.passphrase);
  const ops = request.ops.filter((op) => op.entityId === request.entityId);
  let opened = 0;
  for (const op of ops) {
    if (typeof op.value === "string" && op.value.startsWith("enc:")) {
      await open(key, op.value, op);
      opened += 1;
    }
  }
  const formats = {};
  for (const [field, expected] of Object.entries(request.expected)) {
    const latest = ops.filter((op) => op.field === field).sort((a, b) => b.ts - a.ts)[0];
    if (!latest || typeof latest.value !== "string" || !latest.value.startsWith("enc:")) {
      fail(`no sealed ${field}`);
    }
    if (await open(key, latest.value, latest) !== expected) fail(`unexpected ${field}`);
    formats[field] = latest.value.slice(0, 6);
  }
  return { opened, formats };
}

async function main() {
  if (!subtle || typeof crypto.getRandomValues !== "function") fail("standard WebCrypto is unavailable");
  const [command, ...args] = process.argv.slice(2);
  let result;
  if (command === "selftest" && args.length === 2) {
    result = await selftest(args[0], args[1]);
  } else if (command === "seal" || command === "open") {
    const request = JSON.parse(readFileSync(0, "utf8"));
    result = command === "seal" ? await sealRequest(request) : await openRequest(request);
  } else {
    fail("usage: selftest <vectors> <record> | seal | open");
  }
  process.stdout.write(JSON.stringify(result) + "\n");
}

main().catch((error) => {
  // Messages name the failed check only, never values.
  process.stderr.write(`webcrypto: ${error?.message ?? "failed"}\n`);
  process.exit(1);
});
