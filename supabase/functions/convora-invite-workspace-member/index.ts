// CONVORA workspace invitation endpoint.
// Source scaffold only. Deploy only after staging review and email-provider configuration.
// Required server secrets: SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY.
// Never place the service-role key in browser code.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (body: unknown, status = 200, origin = "*") => new Response(JSON.stringify(body), {
  status,
  headers: { "Content-Type": "application/json; charset=utf-8", "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST,OPTIONS",
    "Vary": "Origin" },
});

Deno.serve(async (req) => {
  const allowedOrigin = Deno.env.get("CONVORA_APP_ORIGIN") ?? "";
  const requestOrigin = req.headers.get("origin") ?? "";
  if (allowedOrigin && requestOrigin && requestOrigin !== allowedOrigin) return json({ error: "Origin not allowed" }, 403, allowedOrigin);
  const corsOrigin = allowedOrigin || requestOrigin || "*";
  if (req.method === "OPTIONS") return new Response("ok", { headers: {
    "Access-Control-Allow-Origin": corsOrigin, "Access-Control-Allow-Headers": "authorization, apikey, content-type",
    "Access-Control-Allow-Methods": "POST,OPTIONS", "Vary": "Origin",
  }});
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405, corsOrigin);

  const authHeader = req.headers.get("authorization") ?? "";
  if (!authHeader.startsWith("Bearer ")) return json({ error: "Sign in is required" }, 401, corsOrigin);
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!url || !anonKey || !serviceKey) return json({ error: "Server configuration is incomplete" }, 503, corsOrigin);

  let body: any;
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body" }, 400, corsOrigin); }
  const workspaceId = String(body?.workspace_id ?? "");
  const email = String(body?.email ?? "").trim().toLowerCase();
  const role = String(body?.role ?? "agent");
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(workspaceId))
    return json({ error: "A valid workspace is required" }, 400, corsOrigin);
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254)
    return json({ error: "Enter a valid email address" }, 400, corsOrigin);
  if (!["agent", "manager"].includes(role)) return json({ error: "Only agent or manager invitations are supported" }, 400, corsOrigin);

  const callerClient = createClient(url, anonKey, { global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false } });
  const { data: userData, error: userError } = await callerClient.auth.getUser();
  if (userError || !userData.user) return json({ error: "Your session is invalid or expired. Sign in again." }, 401, corsOrigin);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: callerMembership, error: memberError } = await admin.from("workspace_members")
    .select("role").eq("workspace_id", workspaceId).eq("user_id", userData.user.id).maybeSingle();
  if (memberError) return json({ error: "Could not verify workspace permissions" }, 500, corsOrigin);
  const callerRole = callerMembership?.role;
  if (!["owner", "admin", "manager"].includes(callerRole))
    return json({ error: "Only workspace owners, admins or managers can invite teammates" }, 403, corsOrigin);
  if (callerRole === "manager" && role !== "agent")
    return json({ error: "Managers may invite agents only" }, 403, corsOrigin);

  const { data: workspace, error: workspaceError } = await admin.from("workspaces")
    .select("id,name").eq("id", workspaceId).maybeSingle();
  if (workspaceError || !workspace) return json({ error: "Workspace not found" }, 404, corsOrigin);

  // Avoid duplicate invites/memberships. Existing accounts must use a reviewed
  // authenticated join flow; this endpoint intentionally invites new accounts only.
  // Search every Auth page so accounts beyond the first 1,000 are not missed.
  // Supabase Auth returns at most 1,000 users per page.
  let existing: { id: string; email?: string } | undefined;
  for (let page = 1; ; page++) {
    const { data: usersPage, error: usersError } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
    if (usersError) return json({ error: "Could not verify whether this email already has an account" }, 500, corsOrigin);
    existing = usersPage.users.find((u) => (u.email ?? "").trim().toLowerCase() === email);
    if (existing || usersPage.users.length < 1000) break;
  }
  if (existing) {
    const { data: existingMembership, error: existingMemberError } = await admin.from("workspace_members")
      .select("workspace_id").eq("user_id", existing.id).limit(1).maybeSingle();
    if (existingMemberError) return json({ error: "Could not verify existing membership" }, 500, corsOrigin);
    return json({ error: existingMembership ? "This email already belongs to a workspace. Existing-user joining is not enabled yet." :
      "This email already has a CONVORA account. Ask the teammate to sign in; existing-user joining is not enabled yet." }, 409, corsOrigin);
  }

  const redirectTo = Deno.env.get("CONVORA_INVITE_REDIRECT_URL") ?? undefined;
  const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
    data: { workspace_name: workspace.name, convora_invited_role: role },
    ...(redirectTo ? { redirectTo } : {}),
  });
  if (inviteError || !invited.user) {
    console.error("Workspace invitation failed", inviteError?.message ?? "No invited user returned");
    return json({ error: "Invitation could not be sent. Check Supabase Auth email settings and allowed redirect URLs." }, 502, corsOrigin);
  }

  const { error: insertError } = await admin.from("workspace_members").insert({
    workspace_id: workspaceId, user_id: invited.user.id, role, invited_email: email,
  });
  if (insertError) {
    console.error("Invitation sent but membership insert failed", insertError.message);
    return json({ error: "The invitation email was sent, but workspace membership could not be saved. Do not resend; an administrator must repair this invitation." }, 500, corsOrigin);
  }
  const { error: auditError } = await admin.from("audit_logs").insert({
    workspace_id: workspaceId, actor_id: userData.user.id, action: "workspace.member_invited",
    entity_type: "workspace_member", entity_id: invited.user.id,
    details: { email, role },
  });
  if (auditError) console.error("Invitation audit event failed", auditError.message);
  return json({ success: true, email, role, audit_logged: !auditError,
    message: "Invitation sent. The teammate must accept the email invitation and sign in." }, 200, corsOrigin);
});
