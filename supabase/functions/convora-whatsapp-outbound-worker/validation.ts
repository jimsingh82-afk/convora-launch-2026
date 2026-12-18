export function safeText(value: unknown, max = 500): string {
  return String(value ?? "").replace(/[\\u0000-\\u001f\\u007f]/g, " ").slice(0, max);
}

export function isValidBearerSecret(header: string, expected: string): boolean {
  if (!expected || !header.startsWith("Bearer ")) return false;
  const supplied = header.slice(7);
  if (!supplied || supplied.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) {
    diff |= supplied.charCodeAt(i) ^ expected.charCodeAt(i);
  }
  return diff === 0;
}

export async function readBoundedProviderJson(response: Response, maxBytes = 64 * 1024): Promise<unknown> {
  const declaredLength = response.headers.get("content-length");
  if (declaredLength && /^\\d+$/.test(declaredLength) && Number(declaredLength) > maxBytes) {
    throw new Error("Meta response exceeded the allowed size");
  }
  if (!response.body) return {};
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel();
        throw new Error("Meta response exceeded the allowed size");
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
  const decoded = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  return decoded ? JSON.parse(decoded) : {};
}

export function validTemplateComponents(value: unknown): value is Array<Record<string, unknown>> {
  if (!Array.isArray(value) || value.length > 10) return false;
  return value.every((component) => {
    if (!component || typeof component !== "object" || Array.isArray(component)) return false;
    const type = String((component as Record<string, unknown>).type ?? "");
    if (!["header", "body", "button"].includes(type)) return false;
    const parameters = (component as Record<string, unknown>).parameters;
    return parameters === undefined || (Array.isArray(parameters) && parameters.length <= 20);
  });
}
