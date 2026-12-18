// CONVORA outbound WhatsApp worker — disabled by default.
// Required Edge Function secrets:
// SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY,
// CONVORA_OUTBOUND_WORKER_SECRET, WHATSAPP_ACCESS_TOKEN, META_GRAPH_API_VERSION.
// Set WHATSAPP_SENDING_ENABLED=true only after non-production end-to-end tests.
// This worker sends approved templates only; it never sends free-form messages.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

type Job = {
  job_id: string;
  workspace_id: string;
  contact_id: string;
  phone_e164: string;
  phone_number_id: string;
  template_name: string;
  language_code: string;
  template_parameters: unknown;
  claim_token: string;
  attempt_count: number;
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });

function safeText(value: unknown, max = 500): string {
  return String(value ?? "").replace(/[\u0000-\u001f\u007f]/g, " ").slice(0, max);
}

async function readBoundedProviderJson(response: Response, maxBytes = 64 * 1024): Promise<unknown> {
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

function validTemplateComponents(value: unknown): value is Array<Record<string, unknown>> {
  if (!Array.isArray(value)) return false;
  if (value.length > 10) return false;
  return value.every((component) => {
    if (!component || typeof component !== "object" || Array.isArray(component)) return false;
    const type = String((component as Record<string, unknown>).type ?? "");
    if (!["header", "body", "button"].includes(type)) return false;
    const parameters = (component as Record<string, unknown>).parameters;
    return parameters === undefined || (Array.isArray(parameters) && parameters.length <= 20);
  });
}

async function finish(
  db: ReturnType<typeof createClient>,
  job: Job,
  status: "submitted" | "failed" | "cancelled" | "needs_reconciliation",
  providerId: string | null,
  code: string | null,
  message: string | null,
) {
  const { data, error } = await db.rpc("convora_finish_whatsapp_job", {
    p_job_id: job.job_id,
    p_claim_token: job.claim_token,
    p_status: status,
    p_provider_message_id: providerId,
    p_error_code: code,
    p_error_message: message,
  });
  if (error) throw error;
  if (data !== true) throw new Error("Job claim expired or no longer belongs to this worker");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const workerSecret = Deno.env.get("CONVORA_OUTBOUND_WORKER_SECRET") ?? "";
  if (!workerSecret) return json({ error: "Worker authentication is not configured" }, 503);
  const authHeader = req.headers.get("authorization") ?? "";
  const supplied = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : "";
  if (!supplied || supplied.length !== workerSecret.length) return json({ error: "Unauthorized" }, 401);
  let secretDiff = 0;
  for (let i = 0; i < workerSecret.length; i++) secretDiff |= supplied.charCodeAt(i) ^ workerSecret.charCodeAt(i);
  if (secretDiff !== 0) return json({ error: "Unauthorized" }, 401);

  // Fail closed: no queue claim and no Meta request unless explicitly enabled.
  if (Deno.env.get("WHATSAPP_SENDING_ENABLED") !== "true") {
    return json({ status: "disabled", message: "WhatsApp sending is disabled. No jobs were claimed." }, 423);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const accessToken = Deno.env.get("WHATSAPP_ACCESS_TOKEN") ?? "";
  const graphVersion = Deno.env.get("META_GRAPH_API_VERSION") ?? "";
  if (!supabaseUrl || !serviceKey || !accessToken || !/^v\d+\.\d+$/.test(graphVersion)) {
    return json({ error: "Server sender configuration is incomplete" }, 503);
  }

  const db = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // One job per invocation is an intentional conservative burst limit.
  const { data: jobs, error: claimError } = await db.rpc("convora_claim_whatsapp_jobs", { p_limit: 1 });
  if (claimError) {
    console.error("Outbound queue claim failed", claimError.message);
    return json({ error: "Could not claim an outbound job" }, 500);
  }
  const job = (Array.isArray(jobs) ? jobs[0] : null) as Job | null;
  if (!job) return json({ status: "idle", processed: 0 });

  let submissionStarted = false;
  try {
    if (!/^\+?\d{8,15}$/.test(job.phone_e164) || !/^\d{5,30}$/.test(job.phone_number_id)) {
      await finish(db, job, "cancelled", null, "INVALID_DESTINATION", "Phone or sender ID is invalid.");
      return json({ status: "cancelled", job_id: job.job_id, reason: "Invalid destination" }, 200);
    }
    if (!validTemplateComponents(job.template_parameters)) {
      await finish(db, job, "cancelled", null, "INVALID_TEMPLATE_PARAMETERS", "Template components are invalid.");
      return json({ status: "cancelled", job_id: job.job_id, reason: "Invalid template parameters" }, 200);
    }

    // Re-check consent, template approval and sender mapping immediately before the provider call.
    const [contactResult, templateResult, connectionResult] = await Promise.all([
      db.from("contacts").select("id,phone_e164,whatsapp_opt_in,opted_in_at,opted_out_at")
        .eq("id", job.contact_id).eq("workspace_id", job.workspace_id).maybeSingle(),
      db.from("whatsapp_message_templates").select("template_name,language_code,approval_status,category")
        .eq("workspace_id", job.workspace_id).eq("template_name", job.template_name)
        .eq("language_code", job.language_code).eq("approval_status", "approved").maybeSingle(),
      db.from("provider_connection_metadata").select("external_phone_number_id,connection_status")
        .eq("workspace_id", job.workspace_id).eq("provider", "whatsapp_cloud")
        .eq("connection_status", "connected").maybeSingle(),
    ]);
    if (contactResult.error || templateResult.error || connectionResult.error) {
      throw new Error("Could not re-validate send authorization");
    }
    const contact = contactResult.data;
    const template = templateResult.data;
    const connection = connectionResult.data;
    if (!contact || contact.whatsapp_opt_in !== true || !contact.opted_in_at || contact.opted_out_at) {
      await finish(db, job, "cancelled", null, "CONSENT_NOT_VALID", "Contact consent is absent or withdrawn.");
      return json({ status: "cancelled", job_id: job.job_id, reason: "Consent is not valid" }, 200);
    }
    if (contact.phone_e164 !== job.phone_e164 || !template || !connection ||
        connection.external_phone_number_id !== job.phone_number_id) {
      await finish(db, job, "cancelled", null, "SEND_AUTHORIZATION_CHANGED", "Template or WhatsApp connection changed.");
      return json({ status: "cancelled", job_id: job.job_id, reason: "Send authorization changed" }, 200);
    }

    // Persist the irreversible-submission boundary before contacting Meta.
    // If the worker crashes after this point, the database will never auto-retry the job.
    const { data: markedSubmitting, error: markError } = await db.rpc("convora_mark_whatsapp_submitting", {
      p_job_id: job.job_id,
      p_claim_token: job.claim_token,
    });
    if (markError || markedSubmitting !== true) {
      throw new Error("Could not durably mark the job as submitting; no Meta request was made");
    }
    submissionStarted = true;

    const destination = job.phone_e164.replace(/[^0-9]/g, "");
    const endpoint = `https://graph.facebook.com/${graphVersion}/${job.phone_number_id}/messages`;
    let providerResponse: Response;
    try {
      providerResponse = await fetch(endpoint, {
        method: "POST",
        headers: {
          authorization: `Bearer ${accessToken}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({
          messaging_product: "whatsapp",
          recipient_type: "individual",
          to: destination,
          type: "template",
          template: {
            name: job.template_name,
            language: { code: job.language_code },
            components: job.template_parameters,
          },
        }),
        signal: AbortSignal.timeout(20_000),
      });
    } catch (error) {
      // A network timeout may happen after Meta accepted the message. Never auto-retry
      // an ambiguous submission: that could send a duplicate. Reconcile manually.
      await finish(db, job, "needs_reconciliation", null, "AMBIGUOUS_PROVIDER_RESULT",
        safeText(error instanceof Error ? error.message : "Network result unknown"));
      return json({ status: "needs_reconciliation", job_id: job.job_id }, 200);
    }

    let providerBody: unknown;
    try {
      providerBody = await readBoundedProviderJson(providerResponse);
    } catch (error) {
      // A response parsing/size failure after submission is ambiguous; never retry automatically.
      await finish(db, job, "needs_reconciliation", null, "AMBIGUOUS_PROVIDER_RESULT",
        safeText(error instanceof Error ? error.message : "Provider response could not be read"));
      return json({ status: "needs_reconciliation", job_id: job.job_id }, 200);
    }
    if (!providerResponse.ok) {
      const error = (providerBody as any)?.error ?? {};
      const code = safeText(error.code ?? providerResponse.status, 80);
      const message = safeText(error.message ?? "Meta rejected the request", 500);
      // 429 is a definite throttling response and may be retried by the queue.
      // Other 4xx and 5xx outcomes are stopped for manual review.
      const retryable = providerResponse.status === 429;
      const uncertain = providerResponse.status >= 500;
      await finish(db, job, retryable ? "failed" : uncertain ? "needs_reconciliation" : "cancelled", null, code, message);
      return json({ status: retryable ? "retry_scheduled" : uncertain ? "needs_reconciliation" : "cancelled", job_id: job.job_id }, 200);
    }

    const providerMessageId = safeText((providerBody as any)?.messages?.[0]?.id, 200);
    if (!providerMessageId || !providerMessageId.startsWith("wamid.")) {
      // Provider may have accepted the request even though its response was malformed.
      await finish(db, job, "needs_reconciliation", null, "AMBIGUOUS_PROVIDER_RESULT", "Meta response did not include a valid message ID.");
      return json({ status: "needs_reconciliation", job_id: job.job_id }, 200);
    }

    // Create/find the conversation only after Meta confirms acceptance.
    let { data: thread, error: threadError } = await db.from("conversations")
      .select("id").eq("workspace_id", job.workspace_id).eq("contact_id", job.contact_id)
      .eq("channel", "whatsapp").in("status", ["open", "pending"])
      .order("last_message_at", { ascending: false }).limit(1).maybeSingle();
    if (threadError) throw threadError;
    if (!thread) {
      const created = await db.from("conversations").insert({
        workspace_id: job.workspace_id, contact_id: job.contact_id,
        channel: "whatsapp", status: "open", last_message_at: new Date().toISOString(),
      }).select("id").single();
      if (created.error?.code === "23505") {
        const retry = await db.from("conversations").select("id")
          .eq("workspace_id", job.workspace_id).eq("contact_id", job.contact_id)
          .eq("channel", "whatsapp").in("status", ["open", "pending"])
          .order("last_message_at", { ascending: false }).limit(1).maybeSingle();
        if (retry.error || !retry.data) throw retry.error ?? new Error("Conversation could not be loaded");
        thread = retry.data;
      } else if (created.error || !created.data) {
        throw created.error ?? new Error("Conversation could not be created");
      } else {
        thread = created.data;
      }
    }

    const { error: messageError } = await db.from("messages").insert({
      workspace_id: job.workspace_id,
      conversation_id: thread.id,
      direction: "outbound",
      body: `[WhatsApp template: ${job.template_name}]`,
      provider_message_id: providerMessageId,
      delivery_status: "sent",
    });
    if (messageError) {
      // Meta already accepted. Do not retry the send; surface for reconciliation.
      await finish(db, job, "needs_reconciliation", providerMessageId, "MESSAGE_PERSISTENCE_FAILED", safeText(messageError.message));
      return json({ status: "needs_reconciliation", job_id: job.job_id }, 200);
    }

    await db.from("conversations").update({ last_message_at: new Date().toISOString() })
      .eq("id", thread.id).eq("workspace_id", job.workspace_id);
    await finish(db, job, "submitted", providerMessageId, null, null);
    return json({ status: "submitted", job_id: job.job_id, provider_message_id: providerMessageId }, 200);
  } catch (error) {
    console.error("Outbound worker failed", safeText(error instanceof Error ? error.message : error));
    try {
      await finish(db, job, submissionStarted ? "needs_reconciliation" : "cancelled", null, "WORKER_INTERNAL_ERROR", "Worker stopped; manual reconciliation required.");
    } catch (finishError) {
      console.error("Could not finalize outbound job", safeText(finishError instanceof Error ? finishError.message : finishError));
    }
    return json({ error: "Outbound worker stopped; inspect server logs and queue state" }, 500);
  }
});
