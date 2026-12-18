// CONVORA Upgrade 05 — WhatsApp Cloud API webhook receiver scaffold.
// This folder matches the existing Supabase function name `convora-whatsapp--webhook-`.
// Source alignment only: deploying still requires reviewed SQL, secrets and staging tests.
// Configure secrets: WHATSAPP_VERIFY_TOKEN, META_APP_SECRET, SUPABASE_URL,
// SUPABASE_SERVICE_ROLE_KEY. Never expose these values to the browser.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "content-type,x-hub-signature-256", "Access-Control-Allow-Methods": "GET,POST,OPTIONS" };
const reply = (body: string, status = 200) => new Response(body, { status, headers: { ...cors, "Content-Type": "text/plain; charset=utf-8" } });

function hex(bytes: ArrayBuffer) {
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
const MAX_WEBHOOK_BODY_BYTES = 1_048_576;
const MAX_WEBHOOK_ENTRIES = 100;
const MAX_WEBHOOK_CHANGES_PER_ENTRY = 100;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

async function readBoundedBody(req: Request, maxBytes: number): Promise<string> {
  const declaredLength = req.headers.get("content-length");
  if (declaredLength !== null) {
    if (!/^\\d+$/.test(declaredLength)) throw new Error("Invalid Content-Length");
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

function isValidWebhookPayload(payload: unknown): boolean {
  if (!isRecord(payload) || !Array.isArray(payload.entry)) return false;
  if (payload.entry.length < 1 || payload.entry.length > MAX_WEBHOOK_ENTRIES) return false;
  for (const entry of payload.entry) {
    if (!isRecord(entry) || !Array.isArray(entry.changes)) return false;
    if (entry.changes.length > MAX_WEBHOOK_CHANGES_PER_ENTRY) return false;
    for (const change of entry.changes) {
      if (!isRecord(change) || typeof change.field !== "string" || !isRecord(change.value)) return false;
    }
  }
  return true;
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
  let raw: string;
  try {
    raw = await readBoundedBody(req, MAX_WEBHOOK_BODY_BYTES);
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    return reply(message === "Webhook body too large" ? "Webhook body too large" : "Invalid request body", message === "Webhook body too large" ? 413 : 400);
  }
  if (!await validSignature(raw, signature, appSecret)) return reply("Invalid signature", 401);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return reply("Server database configuration is incomplete", 503);
  let payload: unknown;
  try { payload = JSON.parse(raw); } catch { return reply("Invalid JSON", 400); }
  if (!isValidWebhookPayload(payload)) return reply("Invalid WhatsApp webhook payload", 400);
  const client = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const eventKey = hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw)));
  // Atomically claim new/failed events. A five-minute lease recovers crashed
  // processing attempts; the claim token fences stale workers from finalizing.
  const { data: claims, error } = await client.rpc("convora_claim_provider_webhook_event", {
    p_provider: "whatsapp_cloud",
    p_event_key: eventKey,
    p_payload: payload,
  });
  if (error) {
    console.error("Webhook event claim failed", error.message);
    return reply("Could not claim webhook event", 500);
  }
  const claim = Array.isArray(claims) ? claims[0] : null;
  const claimToken = claim?.claim_token;
  if (!claim?.event_id || typeof claimToken !== "string") {
    // Already processed/ignored, or another valid worker currently owns its lease.
    return reply("EVENT_ALREADY_RECEIVED");
  }
  // Process signed inbound messages and explicit opt-outs. The phone-number ID
  // must map to exactly one connected workspace; never guess a tenant.
  let optOutsApplied = 0;
  let inboxMessagesStored = 0;
  let deliveryReceiptsHandled = 0;
  try {
    const entries = (payload as any)?.entry;
    if (Array.isArray(entries)) {
      for (const entry of entries) {
        for (const change of (Array.isArray(entry?.changes) ? entry.changes : [])) {
          const value = change?.value;
          const phoneNumberId = String(value?.metadata?.phone_number_id ?? "");
          if (!phoneNumberId || (!Array.isArray(value?.messages) && !Array.isArray(value?.statuses))) continue;

          const { data: connection, error: connectionError } = await client
            .from("provider_connection_metadata")
            .select("workspace_id")
            .eq("provider", "whatsapp_cloud")
            .eq("external_phone_number_id", phoneNumberId)
            .eq("connection_status", "connected")
            .maybeSingle();
          if (connectionError) throw connectionError;
          if (!connection?.workspace_id) continue;

          for (const message of (Array.isArray(value?.messages) ? value.messages : [])) {
            const sender = String(message?.from ?? "").replace(/[^0-9]/g, "");
            if (!/^\d{8,15}$/.test(sender) || !message?.id) continue;

            const messageType = String(message?.type ?? "unknown");
            const textBody = messageType === "text" ? String(message?.text?.body ?? "").trim() : "";
            const stopKeyword = textBody.toUpperCase();
            const isOptOut = ["STOP", "UNSUBSCRIBE", "CANCEL", "END", "QUIT"].includes(stopKeyword);
            const bodyByType: Record<string, string> = {
              image: "[Image message]",
              audio: "[Audio message]",
              video: "[Video message]",
              document: "[Document message]",
              sticker: "[Sticker message]",
              location: "[Location shared]",
              contacts: "[Contact shared]",
              interactive: "[Interactive message]",
              button: "[Button response]",
              reaction: "[Reaction]",
              order: "[Order message]",
            };
            const body = textBody || bodyByType[messageType] || "[Unsupported WhatsApp message]";
            const unixSeconds = Number(message?.timestamp);
            const receivedAt = Number.isFinite(unixSeconds) && unixSeconds > 0
              ? new Date(unixSeconds * 1000).toISOString()
              : new Date().toISOString();

            const profile = Array.isArray(value?.contacts)
              ? value.contacts.find((item: any) => String(item?.wa_id ?? "") === sender)
              : null;
            const contactName = String(profile?.profile?.name ?? "").trim().slice(0, 160) || `+${sender}`;

            // New inbound contacts are NOT treated as opted in. Duplicate imports
            // preserve all existing consent fields, including a prior opt-out.
            const { error: contactUpsertError } = await client.from("contacts").upsert({
              workspace_id: connection.workspace_id,
              name: contactName,
              phone_e164: `+${sender}`,
              whatsapp_opt_in: false,
            }, { onConflict: "workspace_id,phone_e164", ignoreDuplicates: true });
            if (contactUpsertError) throw contactUpsertError;

            const { data: contact, error: contactError } = await client
              .from("contacts")
              .select("id")
              .eq("workspace_id", connection.workspace_id)
              .eq("phone_e164", `+${sender}`)
              .single();
            if (contactError || !contact) throw contactError ?? new Error("Inbound contact could not be loaded");

            if (isOptOut) {
              const { error: optOutError, count } = await client
                .from("contacts")
                .update({ whatsapp_opt_in: false, opted_out_at: receivedAt }, { count: "exact" })
                .eq("workspace_id", connection.workspace_id)
                .eq("id", contact.id);
              if (optOutError) throw optOutError;
              if (count && count > 0) optOutsApplied += count;
            }

            let { data: thread, error: threadError } = await client
              .from("conversations")
              .select("id")
              .eq("workspace_id", connection.workspace_id)
              .eq("contact_id", contact.id)
              .eq("channel", "whatsapp")
              .in("status", ["open", "pending"])
              .order("last_message_at", { ascending: false })
              .limit(1)
              .maybeSingle();
            if (threadError) throw threadError;

            if (!thread) {
              const created = await client.from("conversations").insert({
                workspace_id: connection.workspace_id,
                contact_id: contact.id,
                channel: "whatsapp",
                status: "open",
                last_message_at: receivedAt,
              }).select("id").single();

              if (created.error?.code === "23505") {
                // Another simultaneous webhook created the active thread.
                const retry = await client.from("conversations")
                  .select("id")
                  .eq("workspace_id", connection.workspace_id)
                  .eq("contact_id", contact.id)
                  .eq("channel", "whatsapp")
                  .in("status", ["open", "pending"])
                  .order("last_message_at", { ascending: false })
                  .limit(1)
                  .maybeSingle();
                if (retry.error || !retry.data) throw retry.error ?? new Error("Active inbox thread could not be loaded");
                thread = retry.data;
              } else if (created.error || !created.data) {
                throw created.error ?? new Error("Inbox thread could not be created");
              } else {
                thread = created.data;
              }
            }

            // The database unique index on provider_message_id makes retries safe.
            const { error: messageError } = await client.from("messages").upsert({
              workspace_id: connection.workspace_id,
              conversation_id: thread.id,
              direction: "inbound",
              body,
              provider_message_id: String(message.id),
              delivery_status: "received",
              created_at: receivedAt,
            }, { onConflict: "provider_message_id", ignoreDuplicates: true });
            if (messageError) throw messageError;

            const { error: threadUpdateError } = await client.from("conversations")
              .update({ last_message_at: receivedAt, status: "open" })
              .eq("workspace_id", connection.workspace_id)
              .eq("id", thread.id);
            if (threadUpdateError) throw threadUpdateError;
            inboxMessagesStored += 1;
          }

          // Meta delivery receipts update outbound message status. Use provider
          // timestamps so delayed webhook retries do not overwrite newer receipts.
          for (const receipt of (Array.isArray(value?.statuses) ? value.statuses : [])) {
            const providerMessageId = String(receipt?.id ?? "");
            const rawStatus = String(receipt?.status ?? "").toLowerCase();
            const mappedStatus = ["sent", "delivered", "read", "failed"].includes(rawStatus) ? rawStatus : null;
            if (!providerMessageId || !mappedStatus) continue;

            const statusSeconds = Number(receipt?.timestamp);
            const statusAt = Number.isFinite(statusSeconds) && statusSeconds > 0
              ? new Date(statusSeconds * 1000).toISOString()
              : new Date().toISOString();
            const firstError = Array.isArray(receipt?.errors) ? receipt.errors[0] : null;
            const errorCode = firstError?.code != null ? String(firstError.code).slice(0, 80) : null;
            const errorMessage = firstError?.title != null
              ? String(firstError.title).replace(/[\r\n]+/g, " ").slice(0, 240)
              : null;

            const { error: receiptError } = await client.from("messages").update({
              delivery_status: mappedStatus,
              provider_status_at: statusAt,
              provider_error_code: mappedStatus === "failed" ? errorCode : null,
              provider_error_message: mappedStatus === "failed" ? errorMessage : null,
            })
              .eq("workspace_id", connection.workspace_id)
              .eq("direction", "outbound")
              .eq("provider_message_id", providerMessageId)
              .or(`provider_status_at.is.null,provider_status_at.lte.${statusAt}`);
            if (receiptError) throw receiptError;
            deliveryReceiptsHandled += 1;
          }
        }
      }
    }

    const { data: finalizedEvent, error: statusError } = await client.from("provider_webhook_events").update({
      processing_status: inboxMessagesStored > 0 || optOutsApplied > 0 || deliveryReceiptsHandled > 0 ? "processed" : "ignored",
      processed_at: new Date().toISOString(),
      processing_started_at: null,
      processing_token: null,
      error_message: null,
    }).eq("provider", "whatsapp_cloud").eq("event_key", eventKey)
      .eq("processing_status", "processing")
      .eq("processing_token", claimToken)
      .select("id")
      .maybeSingle();
    if (statusError) throw statusError;
    if (!finalizedEvent?.id) throw new Error("Webhook processing lease was lost before finalization");
  } catch (error) {
    console.error("WhatsApp inbound processing failed", error instanceof Error ? error.message : "unknown error");
    const { error: releaseError } = await client.from("provider_webhook_events").update({
      processing_status: "failed",
      error_message: "Inbound message processing failed",
      processing_started_at: null,
      processing_token: null,
    }).eq("provider", "whatsapp_cloud").eq("event_key", eventKey)
      .eq("processing_status", "processing")
      .eq("processing_token", claimToken);
    if (releaseError) console.error("Webhook claim release failed", releaseError.message);
    return reply("Event stored; webhook processing failed", 500);
  }
  // Inbound messages and outbound delivery receipts are handled; outbound sending is not implemented.
  return reply(inboxMessagesStored > 0 ? "EVENT_RECEIVED_INBOX_STORED" : optOutsApplied > 0 ? "EVENT_RECEIVED_OPT_OUT_APPLIED" : "EVENT_RECEIVED");
});
