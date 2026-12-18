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
