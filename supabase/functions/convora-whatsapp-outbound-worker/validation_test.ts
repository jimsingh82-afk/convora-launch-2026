import {
  isValidBearerSecret,
  readBoundedProviderJson,
  safeText,
  validTemplateComponents,
} from "./validation.ts";

Deno.test("worker bearer secret requires exact non-empty match", () => {
  if (!isValidBearerSecret("Bearer secret-value", "secret-value")) throw new Error("Expected valid secret");
  if (isValidBearerSecret("Bearer wrong-value", "secret-value")) throw new Error("Accepted wrong secret");
  if (isValidBearerSecret("Bearer short", "secret-value")) throw new Error("Accepted wrong length");
  if (isValidBearerSecret("secret-value", "secret-value")) throw new Error("Accepted missing scheme");
  if (isValidBearerSecret("Bearer anything", "")) throw new Error("Accepted empty configured secret");
});

Deno.test("safeText removes control characters and enforces limit", () => {
  const value = safeText("hello\nworld\u0000!", 8);
  if (value !== "hello wo") throw new Error(`Unexpected sanitized value: ${value}`);
});

Deno.test("template components accept supported bounded structures", () => {
  if (!validTemplateComponents([{ type: "body", parameters: [{ type: "text", text: "Hi" }] }])) {
    throw new Error("Rejected valid body component");
  }
  if (validTemplateComponents({ type: "body" })) throw new Error("Accepted non-array");
  if (validTemplateComponents([{ type: "footer" }])) throw new Error("Accepted unsupported component");
  if (validTemplateComponents([{ type: "body", parameters: Array(21).fill({}) }])) {
    throw new Error("Accepted too many parameters");
  }
});

Deno.test("provider JSON reader parses bounded JSON", async () => {
  const result = await readBoundedProviderJson(new Response('{"messages":[{"id":"wamid.test"}]}'));
  if ((result as { messages?: unknown[] }).messages?.length !== 1) throw new Error("JSON was not parsed");
});

Deno.test("provider JSON reader rejects declared and streamed oversize bodies", async () => {
  let declaredRejected = false;
  try {
    await readBoundedProviderJson(new Response("{}", { headers: { "content-length": "999" } }), 10);
  } catch { declaredRejected = true; }
  if (!declaredRejected) throw new Error("Declared oversize body accepted");

  let streamedRejected = false;
  try {
    await readBoundedProviderJson(new Response("12345678901"), 10);
  } catch { streamedRejected = true; }
  if (!streamedRejected) throw new Error("Streamed oversize body accepted");
});

Deno.test("provider JSON reader rejects malformed JSON and invalid UTF-8", async () => {
  let jsonRejected = false;
  try { await readBoundedProviderJson(new Response("{")); } catch { jsonRejected = true; }
  if (!jsonRejected) throw new Error("Malformed JSON accepted");

  let utf8Rejected = false;
  try {
    const body = new Uint8Array([0xff, 0xfe]);
    await readBoundedProviderJson(new Response(body));
  } catch { utf8Rejected = true; }
  if (!utf8Rejected) throw new Error("Invalid UTF-8 accepted");
});
