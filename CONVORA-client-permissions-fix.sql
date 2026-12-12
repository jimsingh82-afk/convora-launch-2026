-- CONVORA: client table permissions repair
-- Run this in Supabase SQL Editor using the project owner account.
-- These grants do NOT bypass Row Level Security (RLS). Existing RLS policies
-- continue to decide which rows each authenticated user may access.

GRANT USAGE ON SCHEMA public TO authenticated;

-- Membership lookup: clients may read membership rows; membership writes stay server-controlled.
GRANT SELECT ON TABLE public.workspace_members TO authenticated;

-- Workspace and profile access used by the account/workspace screens.
GRANT SELECT, INSERT, UPDATE ON TABLE public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.workspaces TO authenticated;

-- CONVORA browser app data. RLS policies remain in force for every operation.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
  public.contacts,
  public.campaigns,
  public.conversations,
  public.messages,
  public.chatbot_settings,
  public.automation_rules,
  public.usage_monthly,
  public.subscriptions,
  public.ad_campaign_drafts,
  public.audit_logs
TO authenticated;

-- The app does not write invitations or provider webhook events from the browser.
-- Do not grant access to service-role-only webhook/event tables.
