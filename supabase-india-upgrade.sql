-- CONVORA India Edition — additive migration. Run after supabase-schema.sql and supabase-auth-workspace.sql.
-- Test on a non-production Supabase project first. This does not enable live payments or messaging.

alter table public.workspaces
  add column if not exists country_code char(2) not null default 'IN',
  add column if not exists currency_code char(3) not null default 'INR',
  add column if not exists locale text not null default 'en-IN';

update public.workspaces
set country_code='IN', currency_code='INR', locale='en-IN', timezone='Asia/Kolkata'
where country_code is null or currency_code is null or locale is null;

create table if not exists public.plan_catalog (
  plan_key text primary key check (plan_key in ('starter','growth','pro','enterprise')),
  display_name text not null,
  monthly_price_paise bigint not null check (monthly_price_paise >= 0),
  annual_price_paise bigint not null check (annual_price_paise >= 0),
  entitlements jsonb not null default '{}'::jsonb,
  is_public boolean not null default true,
  sort_order integer not null default 0,
  updated_at timestamptz not null default now()
);

insert into public.plan_catalog(plan_key,display_name,monthly_price_paise,annual_price_paise,entitlements,sort_order)
values
('starter','Starter',49900,499000,'{"whatsapp_numbers":1,"team_users":1,"contacts":500,"campaign_messages":1000,"ai_replies":500,"workflows":5}'::jsonb,1),
('growth','Growth',99900,999000,'{"whatsapp_numbers":1,"team_users":5,"contacts":5000,"campaign_messages":5000,"ai_replies":3000,"workflows":20}'::jsonb,2),
('pro','Pro',199900,1999000,'{"whatsapp_numbers":3,"team_users":15,"contacts":20000,"campaign_messages":20000,"ai_replies":10000,"workflows":100}'::jsonb,3),
('enterprise','Enterprise',0,0,'{"custom_limits":true,"custom_support":true}'::jsonb,4)
on conflict(plan_key) do update set display_name=excluded.display_name,monthly_price_paise=excluded.monthly_price_paise,annual_price_paise=excluded.annual_price_paise,entitlements=excluded.entitlements,sort_order=excluded.sort_order,updated_at=now();

alter table public.plan_catalog enable row level security;
grant select on public.plan_catalog to anon, authenticated;
drop policy if exists "public can read published India plans" on public.plan_catalog;
create policy "public can read published India plans" on public.plan_catalog
for select to anon, authenticated using (is_public=true);

comment on table public.plan_catalog is 'CONVORA India Edition public INR plan catalogue. Enforce limits in trusted server-side functions.';
