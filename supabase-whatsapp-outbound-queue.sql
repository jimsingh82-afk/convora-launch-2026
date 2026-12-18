-- CONVORA WhatsApp outbound queue foundation.
-- Apply AFTER the base schema, Upgrade 05, membership hardening and tenant/inbox hardening.
-- This creates a protected queue only. It DOES NOT call Meta or send messages.

create table if not exists public.whatsapp_message_templates (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  template_name text not null,
  language_code text not null default 'en',
  category text not null check (category in ('marketing','utility','authentication')),
  approval_status text not null default 'pending'
    check (approval_status in ('pending','approved','rejected','paused','disabled')),
  provider_template_id text,
  components jsonb not null default '[]'::jsonb,
  last_synced_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(workspace_id, template_name, language_code)
);

alter table public.whatsapp_message_templates enable row level security;
revoke all on public.whatsapp_message_templates from anon;
grant select, insert, update, delete on public.whatsapp_message_templates to authenticated;
drop policy if exists "WhatsApp templates admins read" on public.whatsapp_message_templates;
create policy "WhatsApp templates admins read" on public.whatsapp_message_templates
  for select to authenticated
  using (public.has_workspace_role(workspace_id, array['owner','admin','manager']));
drop policy if exists "WhatsApp templates admins manage" on public.whatsapp_message_templates;
drop policy if exists "WhatsApp templates admins insert pending" on public.whatsapp_message_templates;
create policy "WhatsApp templates admins insert pending" on public.whatsapp_message_templates
  for insert to authenticated
  with check (
    approval_status = 'pending'
    and public.has_workspace_role(workspace_id, array['owner','admin'])
  );
drop policy if exists "WhatsApp templates admins update pending" on public.whatsapp_message_templates;
create policy "WhatsApp templates admins update pending" on public.whatsapp_message_templates
  for update to authenticated
  using (
    approval_status = 'pending'
    and public.has_workspace_role(workspace_id, array['owner','admin'])
  )
  with check (
    approval_status = 'pending'
    and public.has_workspace_role(workspace_id, array['owner','admin'])
  );
drop policy if exists "WhatsApp templates admins delete pending" on public.whatsapp_message_templates;
create policy "WhatsApp templates admins delete pending" on public.whatsapp_message_templates
  for delete to authenticated
  using (
    approval_status = 'pending'
    and public.has_workspace_role(workspace_id, array['owner','admin'])
  );

drop trigger if exists whatsapp_message_templates_touch_updated_at on public.whatsapp_message_templates;
create trigger whatsapp_message_templates_touch_updated_at
  before update on public.whatsapp_message_templates
  for each row execute procedure public.touch_updated_at();

drop trigger if exists whatsapp_outbound_jobs_touch_updated_at on public.whatsapp_outbound_jobs;
create trigger whatsapp_outbound_jobs_touch_updated_at
  before update on public.whatsapp_outbound_jobs
  for each row execute procedure public.touch_updated_at();

create table if not exists public.whatsapp_outbound_jobs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  contact_id uuid not null references public.contacts(id) on delete cascade,
  campaign_id uuid references public.campaigns(id) on delete set null,
  template_id uuid not null references public.whatsapp_message_templates(id) on delete restrict,
  idempotency_key text not null,
  template_parameters jsonb not null default '[]'::jsonb,
  consent_verified_at timestamptz not null,
  status text not null default 'queued'
    check (status in ('queued','processing','submitted','failed','cancelled')),
  provider_message_id text,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  last_error_code text,
  last_error_message text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(workspace_id, idempotency_key)
);

create index if not exists whatsapp_outbound_jobs_queue_idx
  on public.whatsapp_outbound_jobs(status, created_at)
  where status in ('queued','failed');
create index if not exists whatsapp_outbound_jobs_contact_idx
  on public.whatsapp_outbound_jobs(workspace_id, contact_id, created_at desc);

alter table public.whatsapp_outbound_jobs enable row level security;
revoke all on public.whatsapp_outbound_jobs from anon, authenticated;
grant select on public.whatsapp_outbound_jobs to authenticated;
grant all on public.whatsapp_outbound_jobs to service_role;
drop policy if exists "WhatsApp outbound jobs managers read" on public.whatsapp_outbound_jobs;
create policy "WhatsApp outbound jobs managers read" on public.whatsapp_outbound_jobs
  for select to authenticated
  using (public.has_workspace_role(workspace_id, array['owner','admin','manager']));

-- Only a manager+ can enqueue. This function validates consent, approved template,
-- connected phone number and workspace relationships atomically. It never sends.
create or replace function public.convora_enqueue_whatsapp_template(
  p_workspace_id uuid,
  p_contact_id uuid,
  p_template_id uuid,
  p_idempotency_key text,
  p_template_parameters jsonb default '[]'::jsonb,
  p_campaign_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_job_id uuid;
  v_contact public.contacts%rowtype;
  v_template public.whatsapp_message_templates%rowtype;
begin
  if auth.uid() is null or not public.has_workspace_role(
    p_workspace_id, array['owner','admin','manager']
  ) then
    raise exception 'Not authorized to enqueue WhatsApp messages';
  end if;

  if p_idempotency_key is null or length(trim(p_idempotency_key)) < 12
     or length(p_idempotency_key) > 160 then
    raise exception 'A valid idempotency key is required';
  end if;

  if jsonb_typeof(coalesce(p_template_parameters, '[]'::jsonb)) <> 'array' then
    raise exception 'Template parameters must be a JSON array';
  end if;

  select * into v_contact
    from public.contacts
   where id = p_contact_id and workspace_id = p_workspace_id
   for share;

  if not found or v_contact.whatsapp_opt_in is not true
     or v_contact.opted_in_at is null or v_contact.opted_out_at is not null then
    raise exception 'Contact does not have valid WhatsApp opt-in consent';
  end if;

  select * into v_template
    from public.whatsapp_message_templates
   where id = p_template_id and workspace_id = p_workspace_id
     and approval_status = 'approved'
   for share;

  if not found then
    raise exception 'An approved WhatsApp template is required';
  end if;

  if not exists (
    select 1 from public.provider_connection_metadata pcm
     where pcm.workspace_id = p_workspace_id
       and pcm.provider = 'whatsapp_cloud'
       and pcm.connection_status = 'connected'
       and nullif(pcm.external_phone_number_id, '') is not null
  ) then
    raise exception 'WhatsApp Cloud connection is not configured';
  end if;

  if p_campaign_id is not null and not exists (
    select 1 from public.campaigns c
     where c.id = p_campaign_id and c.workspace_id = p_workspace_id
  ) then
    raise exception 'Campaign does not belong to this workspace';
  end if;

  insert into public.whatsapp_outbound_jobs (
    workspace_id, contact_id, campaign_id, template_id,
    idempotency_key, template_parameters, consent_verified_at, created_by
  ) values (
    p_workspace_id, p_contact_id, p_campaign_id, p_template_id,
    trim(p_idempotency_key), coalesce(p_template_parameters, '[]'::jsonb),
    now(), auth.uid()
  )
  on conflict (workspace_id, idempotency_key) do nothing
  returning id into v_job_id;

  if v_job_id is null then
    select id into v_job_id from public.whatsapp_outbound_jobs
     where workspace_id = p_workspace_id
       and idempotency_key = trim(p_idempotency_key);

    -- Reusing a key for a different payload is a caller error, not a valid retry.
    if not exists (
      select 1 from public.whatsapp_outbound_jobs j
       where j.id = v_job_id
         and j.contact_id = p_contact_id
         and j.template_id = p_template_id
         and j.campaign_id is not distinct from p_campaign_id
         and j.template_parameters = coalesce(p_template_parameters, '[]'::jsonb)
    ) then
      raise exception 'Idempotency key was already used for a different message';
    end if;
  end if;

  return v_job_id;
end;
$$;

revoke all on function public.convora_enqueue_whatsapp_template(uuid,uuid,uuid,text,jsonb,uuid) from public, anon;
grant execute on function public.convora_enqueue_whatsapp_template(uuid,uuid,uuid,text,jsonb,uuid) to authenticated;

comment on table public.whatsapp_outbound_jobs is
'Protected outbound queue only. A separate reviewed server worker is required to call Meta; no automatic sending is implemented.';
comment on table public.whatsapp_message_templates is
'Workspace template registry. Approval state must be synchronized against Meta before live use.';
