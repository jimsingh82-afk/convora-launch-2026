import {
  isValidWebhookPayload,
  readBoundedBody,
} from "./validation.ts";

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

Deno.test("accepts a minimal WhatsApp webhook envelope", () => {
  assert(isValidWebhookPayload({
    object: "whatsapp_business_account",
    entry: [{ id: "waba", changes: [{ field: "messages", value: { metadata: {} } }] }],
  }), "valid webhook envelope was rejected");
});

Deno.test("rejects non-object and missing-entry payloads", () => {
  assert(!isValidWebhookPayload(null), "null payload accepted");
  assert(!isValidWebhookPayload([]), "array payload accepted");
  assert(!isValidWebhookPayload({ object: "whatsapp_business_account" }), "missing entry accepted");
});

Deno.test("rejects empty entries and malformed changes", () => {
  assert(!isValidWebhookPayload({ entry: [] }), "empty entry list accepted");
  assert(!isValidWebhookPayload({ entry: [{ changes: [] }] }), "empty changes accepted");
  assert(!isValidWebhookPayload({ entry: [{ changes: [{ value: {} }] }] }), "change without field accepted");
  assert(!isValidWebhookPayload({ entry: [{ changes: [{ field: "messages", value: [] }] }] }), "non-object change value accepted");
});

Deno.test("caps entry and change counts", () => {
  assert(!isValidWebhookPayload({ entry: Array.from({ length: 101 }, () => ({ changes: [] })) }), "more than 100 entries accepted");
  assert(!isValidWebhookPayload({ entry: [{ changes: Array.from({ length: 101 }, () => ({ field: "messages", value: {} })) }] }), "more than 100 changes accepted");
});

Deno.test("caps total messages and delivery receipts across the whole payload", () => {
  const accepted = {
    entry: [{ changes: [{ field: "messages", value: { messages: Array.from({ length: 250 }, () => ({})) } }] }],
  };
  assert(isValidWebhookPayload(accepted), "payload at the item limit was rejected");
  const rejected = {
    entry: [{ changes: [{ field: "messages", value: { messages: Array.from({ length: 251 }, () => ({})) } }] }],
  };
  assert(!isValidWebhookPayload(rejected), "payload above the item limit was accepted");
  assert(!isValidWebhookPayload({
    entry: [{ changes: [{ field: "messages", value: { messages: [{}], statuses: "invalid" } }] }],
  }), "non-array message status collection accepted");
});

Deno.test("reads a body within the configured limit", async () => {
  const req = new Request("https://example.test/webhook", { method: "POST", body: '{"entry":[]}' });
  const body = await readBoundedBody(req, 100);
  assert(body === '{"entry":[]}', "request body changed while reading");
});

Deno.test("rejects a declared oversized body before reading", async () => {
  const req = {
    headers: new Headers({ "content-length": "101" }),
    body: new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode("x"));
        controller.close();
      },
    }),
  } as unknown as Request;
  let rejected = false;
  try { await readBoundedBody(req, 100); } catch (error) {
    rejected = error instanceof Error && error.message === "Webhook body too large";
  }
  assert(rejected, "declared oversized body was not rejected");
});

Deno.test("rejects a streamed oversized body without Content-Length", async () => {
  const req = new Request("https://example.test/webhook", { method: "POST", body: "x".repeat(101) });
  let rejected = false;
  try { await readBoundedBody(req, 100); } catch (error) {
    rejected = error instanceof Error && error.message === "Webhook body too large";
  }
  assert(rejected, "streamed oversized body was not rejected");
});

Deno.test("rejects invalid UTF-8", async () => {
  const req = new Request("https://example.test/webhook", {
    method: "POST",
    body: new Uint8Array([0xc3, 0x28]),
  });
  let rejected = false;
  try { await readBoundedBody(req, 100); } catch (error) {
    rejected = error instanceof Error && error.message === "Webhook body is not valid UTF-8";
  }
  assert(rejected, "invalid UTF-8 was not rejected");
});

import { parseProviderTimestamp } from "./validation.ts";

Deno.test("parses valid Meta Unix-second timestamps", () => {
  assert(parseProviderTimestamp(1766000000) === new Date(1766000000 * 1000).toISOString(), "valid numeric timestamp rejected");
  assert(parseProviderTimestamp("1766000000") === new Date(1766000000 * 1000).toISOString(), "valid string timestamp rejected");
  assert(parseProviderTimestamp(" 1766000000") === null, "timestamp with surrounding whitespace accepted");
  assert(parseProviderTimestamp("1766000000.0") === null, "decimal timestamp string accepted");
});

Deno.test("rejects missing, malformed, unsafe and out-of-range provider timestamps", () => {
  for (const value of [null, undefined, "", "1e9", "not-a-time", 0, -1, Number.MAX_SAFE_INTEGER, 8640000000001]) {
    assert(parseProviderTimestamp(value) === null, `invalid timestamp accepted: ${String(value)}`);
  }
});

Deno.test("verifies Meta HMAC-SHA256 signatures for the exact raw body", async () => {
  const raw = '{"entry":[{"id":"waba"}]}';
  const secret = "test-app-secret";
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw));
  const signature = "sha256=" + [...new Uint8Array(mac)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
  const { isValidMetaSignature } = await import("./validation.ts");
  assert(await isValidMetaSignature(raw, signature, secret), "valid signature rejected");
  assert(!await isValidMetaSignature(raw + " ", signature, secret), "signature accepted for changed body");
  assert(!await isValidMetaSignature(raw, signature, "wrong-secret"), "signature accepted for wrong secret");
});

Deno.test("rejects malformed Meta signature headers", async () => {
  const { isValidMetaSignature } = await import("./validation.ts");
  for (const header of ["", "sha256=", "sha1=" + "a".repeat(40), "sha256=" + "A".repeat(64), "sha256=" + "g".repeat(64), "sha256=" + "a".repeat(63)]) {
    assert(!await isValidMetaSignature("body", header, "secret"), `malformed signature accepted: ${header}`);
  }
  assert(!await isValidMetaSignature("body", "sha256=" + "a".repeat(64), ""), "empty secret accepted");
});
