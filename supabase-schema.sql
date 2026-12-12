-- CONVORA initial multi-tenant schema for Supabase/PostgreSQL.
-- Review and run in a new Supabase project. This schema does not connect providers or process payments.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.workspaces (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  owner_id uuid not null references auth.users(id) on delete restrict,
  business_email text,
  business_phone text,
  website text,
  address text,
  gstin text,
  timezone text not null default 'Asia/Kolkata',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.workspace_members (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'member' check (role in ('owner','admin','manager','agent','member')),
  invited_email text,
  created_at timestamptz not null default now(),
  primary key (workspace_id,user_id)
);

create table if not exists public.contacts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null,
  phone_e164 text not null,
  email text,
  segment text,
  whatsapp_opt_in boolean not null default false,
  opt_in_source text,
  opted_in_at timestamptz,
  opted_out_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(workspace_id,phone_e164)
);

create table if not exists public.campaigns (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null,
  audience_filter jsonb not null default '{}'::jsonb,
  message_body text not null default '',
  template_name text,
  status text not null default 'draft' check (status in ('draft','scheduled','queued','sending','completed','paused','failed','cancelled')),
  scheduled_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id uuid references public.contacts(id) on delete set null,
  channel text not null default 'whatsapp',
  external_thread_id text,
  assigned_to uuid references auth.users(id) on delete set null,
  status text not null default 'open' check (status in ('open','pending','resolved','closed')),
  last_message_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  direction text not null check (direction in ('inbound','outbound')),
  body text,
  provider_message_id text,
  delivery_status text not null default 'pending' check (delivery_status in ('pending','sent','delivered','read','failed','received')),
  sent_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.chatbot_settings (
  workspace_id uuid primary key references public.workspaces(id) on delete cascade,
  assistant_name text not null default 'CONVORA Assistant',
  language text not null default 'Auto-detect',
  knowledge_text text not null default '',
  instructions text not null default '',
  human_handoff boolean not null default true,
  enabled boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.automation_rules (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null,
  trigger_type text not null,
  conditions jsonb not null default '{}'::jsonb,
  actions jsonb not null default '[]'::jsonb,
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.usage_monthly (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  month_start date not null,
  contacts_count integer not null default 0 check (contacts_count >= 0),
  campaign_messages integer not null default 0 check (campaign_messages >= 0),
  ai_replies integer not null default 0 check (ai_replies >= 0),
  workflows_count integer not null default 0 check (workflows_count >= 0),
  updated_at timestamptz not null default now(),
  unique(workspace_id,month_start)
);

create table if not exists public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null unique references public.workspaces(id) on delete cascade,
  plan_key text not null default 'starter' check (plan_key in ('starter','growth','pro')),
  billing_period text not null default 'monthly' check (billing_period in ('monthly','annual')),
  status text not null default 'pending' check (status in ('pending','trialing','active','past_due','cancelled','suspended')),
  provider text,
  provider_customer_id text,
  provider_subscription_id text,
  current_period_start timestamptz,
  current_period_end timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ad_campaign_drafts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  title text not null,
  objective text not null,
  platform text not null default 'Meta',
  daily_budget numeric(12,2) not null default 0 check (daily_budget >= 0),
  duration_days integer not null default 1 check (duration_days > 0),
  audience text,
  ad_copy text,
  status text not null default 'draft' check (status in ('draft','ready','archived')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid references public.workspaces(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  entity_type text,
  entity_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create or replace function public.is_workspace_member(target_workspace uuid)
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.workspace_members wm where wm.workspace_id=target_workspace and wm.user_id=auth.uid()) $$;

create or replace function public.has_workspace_role(target_workspace uuid, allowed_roles text[])
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.workspace_members wm where wm.workspace_id=target_workspace and wm.user_id=auth.uid() and wm.role = any(allowed_roles)) $$;

create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$ begin new.updated_at = now(); return new; end $$;

-- Keep profile creation tied to authenticated Supabase sign-up.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$ begin insert into public.profiles(id,full_name) values(new.id,coalesce(new.raw_user_meta_data->>'full_name','')); return new; end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute procedure public.handle_new_user();

-- RLS: users can see only workspaces they belong to; write permissions are role-gated.
alter table public.profiles enable row level security;
alter table public.workspaces enable row level security;
alter table public.workspace_members enable row level security;
alter table public.contacts enable row level security;
alter table public.campaigns enable row level security;
alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.chatbot_settings enable row level security;
alter table public.automation_rules enable row level security;
alter table public.usage_monthly enable row level security;
alter table public.subscriptions enable row level security;
alter table public.ad_campaign_drafts enable row level security;
alter table public.audit_logs enable row level security;

create policy "profiles self read" on public.profiles for select to authenticated using (id=auth.uid());
create policy "profiles self update" on public.profiles for update to authenticated using (id=auth.uid()) with check (id=auth.uid());
create policy "workspace members read workspace" on public.workspaces for select to authenticated using (public.is_workspace_member(id));
create policy "workspace owner creates workspace" on public.workspaces for insert to authenticated with check (owner_id=auth.uid());
create policy "workspace admins update workspace" on public.workspaces for update to authenticated using (public.has_workspace_role(id,array['owner','admin'])) with check (public.has_workspace_role(id,array['owner','admin']));
create policy "members read membership" on public.workspace_members for select to authenticated using (public.is_workspace_member(workspace_id));
create policy "workspace admins manage members" on public.workspace_members for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin'])) with check (public.has_workspace_role(workspace_id,array['owner','admin']));

-- Workspace-scoped operational data.
do $$ declare t text; begin
 foreach t in array array['contacts','campaigns','conversations','messages','chatbot_settings','automation_rules','usage_monthly','subscriptions','ad_campaign_drafts','audit_logs'] loop
  execute format('create policy %I on public.%I for select to authenticated using (public.is_workspace_member(workspace_id))', t||'_member_select',t);
 end loop;
end $$;
create policy "contacts editors manage" on public.contacts for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent']));
create policy "campaign managers manage" on public.campaigns for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager']));
create policy "conversation team manage" on public.conversations for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent']));
create policy "messages team manage" on public.messages for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager','agent']));
create policy "chatbot admins manage" on public.chatbot_settings for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin'])) with check (public.has_workspace_role(workspace_id,array['owner','admin']));
create policy "automation admins manage" on public.automation_rules for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager']));
create policy "usage admins read" on public.usage_monthly for select to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin']));
create policy "subscription owners read" on public.subscriptions for select to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin']));
create policy "ad drafts marketers manage" on public.ad_campaign_drafts for all to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin','manager'])) with check (public.has_workspace_role(workspace_id,array['owner','admin','manager']));
create policy "audit admins read" on public.audit_logs for select to authenticated using (public.has_workspace_role(workspace_id,array['owner','admin']));

-- Updated-at triggers.
do $$ declare t text; begin
 foreach t in array array['profiles','workspaces','contacts','campaigns','conversations','chatbot_settings','automation_rules','usage_monthly','subscriptions','ad_campaign_drafts'] loop
  execute format('drop trigger if exists %I on public.%I',t||'_touch_updated_at',t);
  execute format('create trigger %I before update on public.%I for each row execute procedure public.touch_updated_at()',t||'_touch_updated_at',t);
 end loop;
end $$;

-- Important: keep provider tokens in Edge Function secrets, never in these tables or browser code.
