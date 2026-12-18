-- CONVORA contact-consent audit hardening.
-- Apply after supabase-schema.sql. This migration is NOT applied automatically.
-- It records opt-outs and requires audit metadata for opted-in contacts.

begin;

-- Fail safely rather than silently rewriting existing consent records.
do $$
begin
  if exists (
    select 1 from public.contacts
    where whatsapp_opt_in = true
      and (nullif(btrim(opt_in_source), '') is null or opted_in_at is null)
  ) then
    raise exception 'Consent hardening stopped: opted-in contacts are missing opt_in_source or opted_in_at. Review and repair those records before retrying.';
  end if;
end;
$$;

create or replace function public.enforce_contact_consent_audit()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if old.whatsapp_opt_in = true and new.whatsapp_opt_in = false then
    new.opted_out_at := coalesce(new.opted_out_at, now());
  elsif old.whatsapp_opt_in = false and new.whatsapp_opt_in = false
        and old.opted_out_at is not null and new.opted_out_at is null then
    -- Keep the historical opt-out timestamp; ordinary edits must not erase it.
    new.opted_out_at := old.opted_out_at;
  elsif old.whatsapp_opt_in = false and new.whatsapp_opt_in = true then
    if nullif(btrim(new.opt_in_source), '') is null
       or new.opted_in_at is null
       or (old.opted_out_at is not null and new.opted_in_at <= old.opted_out_at) then
      raise exception 'A renewed WhatsApp opt-in requires a new source and timestamp later than the recorded opt-out.'
        using errcode = '23514';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists contacts_consent_audit on public.contacts;
create trigger contacts_consent_audit
before update of whatsapp_opt_in, opt_in_source, opted_in_at, opted_out_at
on public.contacts
for each row execute function public.enforce_contact_consent_audit();

alter table public.contacts
  drop constraint if exists contacts_opt_in_audit_required;
alter table public.contacts
  add constraint contacts_opt_in_audit_required
  check (
    whatsapp_opt_in = false
    or (nullif(btrim(opt_in_source), '') is not null and opted_in_at is not null)
  );

revoke all on function public.enforce_contact_consent_audit() from public, anon, authenticated;

comment on function public.enforce_contact_consent_audit() is
'Maintains opt-out audit timestamps and requires fresh provenance when a contact is opted in again.';

commit;
