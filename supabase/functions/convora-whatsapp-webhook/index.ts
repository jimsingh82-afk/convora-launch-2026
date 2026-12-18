// CONVORA Upgrade 05 — WhatsApp Cloud API webhook receiver scaffold.
// IMPORTANT: This folder name does not match the already-configured Supabase function name.
// Do not deploy this folder as-is; doing so would create a separate webhook endpoint.
// Reconcile the folder and deployed function name before any future deployment.
// Configure secrets: WHATSAPP_VERIFY_TOKEN, META_APP_SECRET, SUPABASE_URL,
// SUPABASE_SERVICE_ROLE_KEY. Never expose these values to the browser.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "content-type,x-hub-signature-256", "Access-Control-Allow-Methods": "GET,POST,OPTIONS" };
const reply = (body: string, status = 200) => new Response(body, { status, headers: { ...cors, "Content-Type": "text/plain; charset=utf-8" } });

function hex(bytes: ArrayBuffer) {
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function validSignature(raw: string, header: string, secret: string) {
  if (!header.startsWith("sha256=")) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw));
  const expected = `sha256=${hex(mac)}`;
  if (expected.length !== header.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ header.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const verifyToken = Deno.env.get("WHATSAPP_VERIFY_TOKEN") ?? "";
  if (req.method === "GET") {
    const u = new URL(req.url);
    const mode = u.searchParams.get("hub.mode");
    const token = u.searchParams.get("hub.verify_token");
    const challenge = u.searchParams.get("hub.challenge");
    if (mode === "subscribe" && verifyToken && token === verifyToken && challenge) return reply(challenge);
    return reply("Webhook verification failed", 403);
  }
  if (req.method !== "POST") return reply("Method not allowed", 405);

  const appSecret = Deno.env.get("META_APP_SECRET") ?? "";
  const signature = req.headers.get("x-hub-signature-256") ?? "";
  if (!appSecret) return reply("Webhook secret is not configured", 503);
  const raw = await req.text();
  if (!await validSignature(raw, signature, appSecret)) return reply("Invalid signature", 401);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return reply("Server database configuration is incomplete", 503);
  let payload: unknown;
  try { payload = JSON.parse(raw); } catch { return reply("Invalid JSON", 400); }
  const client = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const eventKey = hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw)));\n  const { error } = await client.from("provider_webhook_events").upsert({ provider: "whatsapp_cloud", event_key: eventKey, payload, processing_status: "received" }, { onConflict: "provider,event_key", ignoreDuplicates: true });
  if (error) {
    console.error("Webhook event persistence failed", error.message);
    return reply("Could not persist webhook event", 500);
  }
  // A separate trusted processor must map events into conversations/messages,
  // deduplicate provider message IDs, and enforce opt-in/template rules.
  return reply("EVENT_RECEIVED");
});
