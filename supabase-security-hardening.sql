-- CONVORA security hardening: keep membership helper RPCs private to signed-in users.
-- These SECURITY DEFINER functions are used by RLS policies. They must not be callable
-- by anonymous users; authenticated users need EXECUTE for policy evaluation.
revoke all on function public.is_workspace_member(uuid) from public, anon;
revoke all on function public.has_workspace_role(uuid, text[]) from public, anon;
grant execute on function public.is_workspace_member(uuid) to authenticated;
grant execute on function public.has_workspace_role(uuid, text[]) to authenticated;

-- Trigger-only helpers are not intended as client RPC endpoints.
revoke all on function public.handle_new_user() from public, anon, authenticated;
revoke all on function public.touch_updated_at() from public, anon, authenticated;
