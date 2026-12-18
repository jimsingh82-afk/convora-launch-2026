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
  const eventKey = hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw)));
  const { error } = await client.from("provider_webhook_events").upsert({ provider: "whatsapp_cloud", event_key: eventKey, payload, processing_status: "received" }, { onConflict: "provider,event_key", ignoreDuplicates: true });
  if (error) {
    console.error("Webhook event persistence failed", error.message);
    return reply("Could not persist webhook event", 500);
  }
  // Process explicit inbound opt-out keywords only after Meta signature verification.
  // The phone-number ID maps the webhook to one CONVORA workspace; never guess a tenant.
  let optOutsApplied = 0;
  try {
    const entries = (payload as any)?.entry;
    if (Array.isArray(entries)) {
      for (const entry of entries) {
        for (const change of (Array.isArray(entry?.changes) ? entry.changes : [])) {
          const value = change?.value;
          const phoneNumberId = String(value?.metadata?.phone_number_id ?? "");
          if (!phoneNumberId || !Array.isArray(value?.messages)) continue;
          const { data: connection, error: connectionError } = await client
            .from("provider_connection_metadata")
            .select("workspace_id")
            .eq("provider", "whatsapp_cloud")
            .eq("external_phone_number_id", phoneNumberId)
            .eq("connection_status", "connected")
            .maybeSingle();
          if (connectionError) throw connectionError;
          if (!connection?.workspace_id) continue;

          for (const message of value.messages) {
            if (message?.type !== "text") continue;
            const body = String(message?.text?.body ?? "").trim().toUpperCase();
            if (!["STOP", "UNSUBSCRIBE", "CANCEL", "END", "QUIT"].includes(body)) continue;
            const sender = String(message?.from ?? "").replace(/[^0-9]/g, "");
            if (!/^\\d{8,15}$/.test(sender)) continue;
            const { error: updateError, count } = await client
              .from("contacts")
              .update({ whatsapp_opt_in: false, opted_out_at: new Date().toISOString() }, { count: "exact" })
              .eq("workspace_id", connection.workspace_id)
              .eq("phone_e164", `+${sender}`);
            if (updateError) throw updateError;
            if (count && count > 0) optOutsApplied += count;
          }
        }
      }
    }
    const { error: statusError } = await client.from("provider_webhook_events").update({
      processing_status: optOutsApplied > 0 ? "processed" : "ignored",
      processed_at: new Date().toISOString()
    }).eq("provider", "whatsapp_cloud").eq("event_key", eventKey);
    if (statusError) throw statusError;
  } catch (error) {
    console.error("WhatsApp opt-out processing failed", error instanceof Error ? error.message : "unknown error");
    await client.from("provider_webhook_events").update({ processing_status: "failed", error_message: "Opt-out processing failed" }).eq("provider", "whatsapp_cloud").eq("event_key", eventKey);
    return reply("Event stored; opt-out processing failed", 500);
  }
  // This handles explicit STOP-style opt-outs only; it does not process messages into the inbox.
  return reply(optOutsApplied > 0 ? "EVENT_RECEIVED_OPT_OUT_APPLIED" : "EVENT_RECEIVED");
});
