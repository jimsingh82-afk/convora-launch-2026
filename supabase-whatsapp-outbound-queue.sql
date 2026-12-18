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
grant all on public.whatsapp_message_templates to service_role;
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
    check (status in ('queued','processing','submitting','submitted','failed','cancelled','needs_reconciliation')),
  provider_message_id text,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  claim_token uuid,
  lease_until timestamptz,
  last_attempt_at timestamptz,
  next_attempt_at timestamptz not null default now(),
  last_error_code text,
  last_error_message text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(workspace_id, idempotency_key)
);

alter table public.whatsapp_outbound_jobs
  add column if not exists next_attempt_at timestamptz not null default now();

-- Keep the expanded lifecycle constraint correct even if this script is rerun.
alter table public.whatsapp_outbound_jobs drop constraint if exists whatsapp_outbound_jobs_status_check;
alter table public.whatsapp_outbound_jobs add constraint whatsapp_outbound_jobs_status_check
  check (status in ('queued','processing','submitting','submitted','failed','cancelled','needs_reconciliation'));

create index if not exists whatsapp_outbound_jobs_queue_idx
  on public.whatsapp_outbound_jobs(status, created_at)
  where status in ('queued','failed');
create index if not exists whatsapp_outbound_jobs_contact_idx
  on public.whatsapp_outbound_jobs(workspace_id, contact_id, created_at desc);
create index if not exists whatsapp_outbound_jobs_retry_idx
  on public.whatsapp_outbound_jobs(next_attempt_at, created_at)
  where status = 'failed';

drop trigger if exists whatsapp_message_templates_touch_updated_at on public.whatsapp_message_templates;
create trigger whatsapp_message_templates_touch_updated_at
  before update on public.whatsapp_message_templates
  for each row execute procedure public.touch_updated_at();

drop trigger if exists whatsapp_outbound_jobs_touch_updated_at on public.whatsapp_outbound_jobs;
create trigger whatsapp_outbound_jobs_touch_updated_at
  before update on public.whatsapp_outbound_jobs
  for each row execute procedure public.touch_updated_at();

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

-- Claiming is service-role-only. Jobs have a short lease so a crashed worker can recover them.
-- Persistent per-workspace rate control. The default is one reserved send per rolling minute.
-- The worker can only consume a slot through the service-role claim RPC.
create table if not exists public.whatsapp_outbound_rate_limits (
  workspace_id uuid primary key references public.workspaces(id) on delete cascade,
  window_started_at timestamptz not null default now(),
  sends_reserved integer not null default 0 check (sends_reserved >= 0),
  max_per_minute integer not null default 1 check (max_per_minute between 1 and 60),
  updated_at timestamptz not null default now()
);
alter table public.whatsapp_outbound_rate_limits enable row level security;
revoke all on public.whatsapp_outbound_rate_limits from public, anon, authenticated;
grant all on public.whatsapp_outbound_rate_limits to service_role;

create or replace function public.convora_claim_whatsapp_jobs(p_limit integer default 10)
returns table (
  job_id uuid,
  workspace_id uuid,
  contact_id uuid,
  phone_e164 text,
  phone_number_id text,
  template_name text,
  language_code text,
  template_parameters jsonb,
  claim_token uuid,
  attempt_count integer
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_candidate record;
  v_rate public.whatsapp_outbound_rate_limits%rowtype;
  v_claim_token uuid;
  v_attempt_count integer;
  v_claimed integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required';
  end if;

  -- A worker crash after the durable submission marker is ambiguous. Never retry it.
  update public.whatsapp_outbound_jobs
     set status = 'needs_reconciliation',
         claim_token = null,
         lease_until = null,
         last_error_code = 'SUBMISSION_OUTCOME_UNKNOWN',
         last_error_message = 'Worker lease expired after submission was marked. Check Meta before any retry.',
         updated_at = now()
   where status = 'submitting'
     and lease_until < now();

  update public.whatsapp_outbound_jobs
     set status = 'failed',
         claim_token = null,
         lease_until = null,
         last_error_code = 'MAX_ATTEMPTS_EXCEEDED',
         last_error_message = 'Worker lease expired before submission after the retry limit.',
         updated_at = now()
   where status = 'processing'
     and lease_until < now()
     and attempt_count >= 5;

  for v_candidate in
    select j.id, j.workspace_id
      from public.whatsapp_outbound_jobs j
      join public.contacts c
        on c.id = j.contact_id and c.workspace_id = j.workspace_id
      join public.whatsapp_message_templates t
        on t.id = j.template_id and t.workspace_id = j.workspace_id
      join public.provider_connection_metadata pcm
        on pcm.workspace_id = j.workspace_id
       and pcm.provider = 'whatsapp_cloud'
       and pcm.connection_status = 'connected'
       and nullif(pcm.external_phone_number_id, '') is not null
     where j.attempt_count < 5
       and (
         j.status = 'queued'
          or (j.status = 'failed' and j.next_attempt_at <= now())
         or (j.status = 'processing' and j.lease_until < now())
       )
       and c.whatsapp_opt_in is true
       and c.opted_in_at is not null
       and c.opted_out_at is null
       and t.approval_status = 'approved'
       -- Select at most the oldest eligible job per workspace so a throttled
       -- workspace cannot block other workspaces behind its queue backlog.
       and j.id = (
         select first_job.id
           from public.whatsapp_outbound_jobs first_job
           join public.contacts first_contact
             on first_contact.id = first_job.contact_id
            and first_contact.workspace_id = first_job.workspace_id
           join public.whatsapp_message_templates first_template
             on first_template.id = first_job.template_id
            and first_template.workspace_id = first_job.workspace_id
          where first_job.workspace_id = j.workspace_id
            and first_job.attempt_count < 5
            and (
              first_job.status = 'queued'
               or (first_job.status = 'failed' and first_job.next_attempt_at <= now())
              or (first_job.status = 'processing' and first_job.lease_until < now())
            )
            and first_contact.whatsapp_opt_in is true
            and first_contact.opted_in_at is not null
            and first_contact.opted_out_at is null
            and first_template.approval_status = 'approved'
          order by first_job.created_at, first_job.id
          limit 1
       )
     order by j.created_at
     for update of j skip locked
     limit greatest(1, least(coalesce(p_limit, 10), 25))
  loop
    insert into public.whatsapp_outbound_rate_limits (workspace_id)
    values (v_candidate.workspace_id)
    on conflict (workspace_id) do nothing;

    select * into v_rate
      from public.whatsapp_outbound_rate_limits
     where workspace_id = v_candidate.workspace_id
     for update;

    if v_rate.window_started_at <= now() - interval '1 minute' then
      update public.whatsapp_outbound_rate_limits
         set window_started_at = now(), sends_reserved = 0, updated_at = now()
       where workspace_id = v_candidate.workspace_id
      returning * into v_rate;
    end if;

    -- A rate-limited job remains queued/failed and does not consume a send attempt.
    if v_rate.sends_reserved >= v_rate.max_per_minute then
      continue;
    end if;

    update public.whatsapp_outbound_rate_limits
       set sends_reserved = sends_reserved + 1, updated_at = now()
     where workspace_id = v_candidate.workspace_id;

    update public.whatsapp_outbound_jobs
       set status = 'processing',
           attempt_count = attempt_count + 1,
           claim_token = gen_random_uuid(),
           lease_until = now() + interval '5 minutes',
           last_attempt_at = now(),
           updated_at = now()
     where id = v_candidate.id
    returning claim_token, attempt_count into v_claim_token, v_attempt_count;

    if v_claim_token is not null then
      return query
      select j.id, j.workspace_id, j.contact_id, c.phone_e164,
             pcm.external_phone_number_id, t.template_name, t.language_code,
             j.template_parameters, j.claim_token, j.attempt_count
        from public.whatsapp_outbound_jobs j
        join public.contacts c
          on c.id = j.contact_id and c.workspace_id = j.workspace_id
        join public.whatsapp_message_templates t
          on t.id = j.template_id and t.workspace_id = j.workspace_id
        join public.provider_connection_metadata pcm
          on pcm.workspace_id = j.workspace_id
         and pcm.provider = 'whatsapp_cloud'
         and pcm.connection_status = 'connected'
       where j.id = v_candidate.id;
      v_claimed := v_claimed + 1;
      if v_claimed >= greatest(1, least(coalesce(p_limit, 10), 25)) then
        return;
      end if;
    end if;
  end loop;
end;
$$;
revoke all on function public.convora_claim_whatsapp_jobs(integer) from public, anon, authenticated;
grant execute on function public.convora_claim_whatsapp_jobs(integer) to service_role;

create or replace function public.convora_mark_whatsapp_submitting(
  p_job_id uuid,
  p_claim_token uuid
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_updated integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required';
  end if;

  -- Recheck consent and template approval at the durable pre-submission boundary.
  -- A job claimed before an opt-out must not proceed to the provider afterward.
  update public.whatsapp_outbound_jobs j
     set status = 'submitting',
         lease_until = now() + interval '5 minutes',
         updated_at = now()
   where j.id = p_job_id
     and j.status = 'processing'
     and j.claim_token = p_claim_token
     and j.lease_until > now()
     and exists (
       select 1 from public.contacts c
        where c.id = j.contact_id
          and c.workspace_id = j.workspace_id
          and c.whatsapp_opt_in is true
          and c.opted_in_at is not null
          and c.opted_out_at is null
     )
     and exists (
       select 1 from public.whatsapp_message_templates t
        where t.id = j.template_id
          and t.workspace_id = j.workspace_id
          and t.approval_status = 'approved'
     )
     and exists (
       select 1 from public.provider_connection_metadata pcm
        where pcm.workspace_id = j.workspace_id
          and pcm.provider = 'whatsapp_cloud'
          and pcm.connection_status = 'connected'
          and nullif(pcm.external_phone_number_id, '') is not null
     );

  get diagnostics v_updated = row_count;
  return v_updated = 1;
end;
$$;

revoke all on function public.convora_mark_whatsapp_submitting(uuid,uuid) from public, anon, authenticated;
grant execute on function public.convora_mark_whatsapp_submitting(uuid,uuid) to service_role;

create or replace function public.convora_finish_whatsapp_job(
  p_job_id uuid,
  p_claim_token uuid,
  p_status text,
  p_provider_message_id text default null,
  p_error_code text default null,
  p_error_message text default null
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_updated integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required';
  end if;
  if p_status not in ('submitted','failed','cancelled','needs_reconciliation') then
    raise exception 'Invalid final job status';
  end if;
  if p_status = 'submitted' and nullif(p_provider_message_id, '') is null then
    raise exception 'Provider message ID is required for submitted jobs';
  end if;

  update public.whatsapp_outbound_jobs
     set status = p_status,
         provider_message_id = case when p_provider_message_id is not null then p_provider_message_id else provider_message_id end,
         last_error_code = case when p_status in ('failed','needs_reconciliation','cancelled') then left(p_error_code, 80) else null end,
         last_error_message = case when p_status in ('failed','needs_reconciliation','cancelled') then left(p_error_message, 500) else null end,
         next_attempt_at = case
           when p_status = 'failed' then now() +
             (least(3600, 30 * power(2, least(attempt_count - 1, 7)))::text || ' seconds')::interval
           else next_attempt_at
         end,
         claim_token = null,
         lease_until = null,
         updated_at = now()
   where id = p_job_id
     and status in ('processing','submitting')
     and claim_token = p_claim_token;

  get diagnostics v_updated = row_count;
  return v_updated = 1;
end;
$$;
revoke all on function public.convora_finish_whatsapp_job(uuid,uuid,text,text,text,text) from public, anon, authenticated;
grant execute on function public.convora_finish_whatsapp_job(uuid,uuid,text,text,text,text) to service_role;

comment on table public.whatsapp_outbound_jobs is
'Protected outbound queue with persistent workspace rate reservations and a durable pre-submission marker. Ambiguous submissions require manual reconciliation.';
comment on table public.whatsapp_message_templates is
'Workspace template registry. Approval state must be synchronized against Meta before live use.';
