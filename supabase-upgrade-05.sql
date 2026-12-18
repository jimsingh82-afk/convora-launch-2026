-- CONVORA Upgrade 05: integration foundation (additive migration)
-- Run AFTER supabase-schema.sql and supabase-auth-workspace.sql. No separate Upgrade 04 SQL file is required by this migration.
-- This migration does NOT activate message sending, AI responses, invitations or payments.

create extension if not exists pgcrypto;

-- Keep a non-secret provider connection record. Tokens and app secrets belong in
-- Supabase Edge Function secrets, never in this table or browser storage.
create table if not exists public.provider_connection_metadata (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  provider text not null check (provider in ('whatsapp_cloud','openai','razorpay','cashfree','meta_ads')),
  external_account_id text,
  external_phone_number_id text,
  display_name text,
  connection_status text not null default 'not_configured'
    check (connection_status in ('not_configured','pending','connected','error','disconnected')),
  last_verified_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(workspace_id, provider)
);

alter table public.provider_connection_metadata enable row level security;
grant select, insert, update, delete on public.provider_connection_metadata to authenticated;
drop policy if exists "provider metadata admins read" on public.provider_connection_metadata;
create policy "provider metadata admins read" on public.provider_connection_metadata
  for select to authenticated
  using (public.has_workspace_role(workspace_id, array['owner','admin']));
drop policy if exists "provider metadata admins manage" on public.provider_connection_metadata;
create policy "provider metadata admins manage" on public.provider_connection_metadata
  for all to authenticated
  using (public.has_workspace_role(workspace_id, array['owner','admin']))
  with check (public.has_workspace_role(workspace_id, array['owner','admin']));

-- Webhook inbox is service-role-only. Do not grant anon/authenticated access.
create table if not exists public.provider_webhook_events (
  id uuid primary key default gen_random_uuid(),
  provider text not null check (provider in ('whatsapp_cloud','razorpay','cashfree','meta_ads')),
  event_key text,
  payload jsonb not null,
  processing_status text not null default 'received'
    check (processing_status in ('received','processing','processed','failed','ignored')),
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  error_message text
);
create unique index if not exists provider_webhook_events_provider_event_key_uidx\n  on public.provider_webhook_events(provider, event_key) where event_key is not null;\ncreate index if not exists provider_webhook_events_status_received_idx
  on public.provider_webhook_events(processing_status, received_at);
create unique index if not exists provider_webhook_events_provider_key_idx
  on public.provider_webhook_events(provider, event_key) where event_key is not null;
alter table public.provider_webhook_events enable row level security;
revoke all on public.provider_webhook_events from anon, authenticated;
grant all on public.provider_webhook_events to service_role;

-- Conversation/message lookup and webhook idempotency indexes.
create index if not exists conversations_workspace_last_message_idx
  on public.conversations(workspace_id, last_message_at desc);
create index if not exists messages_conversation_created_idx
  on public.messages(conversation_id, created_at desc);
create unique index if not exists messages_provider_message_id_idx
  on public.messages(provider_message_id) where provider_message_id is not null;
create index if not exists workspace_members_user_idx on public.workspace_members(user_id);

-- A workspace invitation record is created by a future protected Edge Function.
-- The table intentionally has no client INSERT/UPDATE policy.
create table if not exists public.workspace_invitations (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  email text not null,
  role text not null default 'agent' check (role in ('admin','manager','agent','member')),
  invited_by uuid not null references auth.users(id) on delete restrict,
  invitation_token_hash text not null unique,
  expires_at timestamptz not null,
  accepted_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.workspace_invitations enable row level security;
revoke all on public.workspace_invitations from anon, authenticated;
grant all on public.workspace_invitations to service_role;

-- Record provider webhook and integration changes in the existing audit log from
-- trusted server-side code only. No browser-visible provider secrets are stored.
comment on table public.provider_connection_metadata is
  'Non-secret provider identifiers and connection state only; secrets must be Edge Function secrets.';
comment on table public.provider_webhook_events is
  'Private service-role-only webhook inbox. Add retention and a verified processor before production.';
comment on table public.workspace_invitations is
  'Private invitation queue. Only a protected server-side function may create or accept invitations.';
