// Pure request parsing and shape validation helpers for the WhatsApp webhook.
export const MAX_WEBHOOK_BODY_BYTES = 1_048_576;
export const MAX_WEBHOOK_ENTRIES = 100;
export const MAX_WEBHOOK_CHANGES_PER_ENTRY = 100;
// Bound downstream database work per signed request, not only JSON byte size.
export const MAX_WEBHOOK_ITEMS = 250;

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export async function readBoundedBody(req: Request, maxBytes: number): Promise<string> {
  const declaredLength = req.headers.get("content-length");
  if (declaredLength !== null) {
    if (!/^\d+$/.test(declaredLength)) throw new Error("Invalid Content-Length");
    if (Number(declaredLength) > maxBytes) throw new Error("Webhook body too large");
  }
  if (!req.body) throw new Error("Missing request body");
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel("Webhook body too large");
        throw new Error("Webhook body too large");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new Error("Webhook body is not valid UTF-8");
  }
}

export function isValidWebhookPayload(payload: unknown): boolean {
  if (!isRecord(payload) || !Array.isArray(payload.entry)) return false;
  if (payload.entry.length < 1 || payload.entry.length > MAX_WEBHOOK_ENTRIES) return false;
  let itemCount = 0;
  for (const entry of payload.entry) {
    if (!isRecord(entry) || !Array.isArray(entry.changes)) return false;
    if (entry.changes.length < 1 || entry.changes.length > MAX_WEBHOOK_CHANGES_PER_ENTRY) return false;
    for (const change of entry.changes) {
      if (!isRecord(change) || typeof change.field !== "string" || !isRecord(change.value)) return false;
      const messages = change.value.messages;
      const statuses = change.value.statuses;
      if (messages !== undefined && !Array.isArray(messages)) return false;
      if (statuses !== undefined && !Array.isArray(statuses)) return false;
      itemCount += (Array.isArray(messages) ? messages.length : 0)
        + (Array.isArray(statuses) ? statuses.length : 0);
      if (itemCount > MAX_WEBHOOK_ITEMS) return false;
    }
  }
  return true;
}

// Meta timestamps are Unix seconds. Keep them within JavaScript's valid Date range.
export function parseProviderTimestamp(value: unknown): string | null {
  const seconds = typeof value === "number" ? value : typeof value === "string" && /^\d+$/.test(value) ? Number(value) : NaN;
  if (!Number.isSafeInteger(seconds) || seconds <= 0 || seconds > 8_640_000_000_000) return null;
  const date = new Date(seconds * 1000);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

/** Verify Meta's HMAC-SHA256 signature against the exact raw request body. */
export async function isValidMetaSignature(raw: string, header: string, secret: string): Promise<boolean> {
  if (!secret || !/^sha256=[0-9a-f]{64}$/.test(header)) return false;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw));
  const expected = "sha256=" + [...new Uint8Array(mac)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
  if (expected.length !== header.length) return false;
  let difference = 0;
  for (let index = 0; index < expected.length; index++) {
    difference |= expected.charCodeAt(index) ^ header.charCodeAt(index);
  }
  return difference === 0;
}
