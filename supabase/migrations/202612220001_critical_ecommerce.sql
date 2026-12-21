-- Trusted administrator roles and idempotent payment confirmation.
create table if not exists public.user_roles(
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check(role in ('customer','admin')),
  created_at timestamptz not null default now(),
  primary key(user_id,role)
);
insert into public.store_settings(setting_key,setting_value) values('active_pod_provider','printrove') on conflict(setting_key) do update set setting_value='printrove',updated_at=now();
insert into public.user_roles(user_id,role)
select id,role from public.profiles
on conflict(user_id,role) do nothing;
create or replace function public.add_user_role_from_profile() returns trigger
language plpgsql security definer set search_path=public as $$
begin insert into public.user_roles(user_id,role) values(new.id,new.role) on conflict(user_id,role) do nothing; return new; end $$;
drop trigger if exists profile_add_user_role on public.profiles;
create trigger profile_add_user_role after insert on public.profiles for each row execute function public.add_user_role_from_profile();
alter table public.user_roles enable row level security;
drop policy if exists "users read own roles" on public.user_roles;
create policy "users read own roles" on public.user_roles for select using(user_id=auth.uid());
drop policy if exists "admins manage user roles" on public.user_roles;
create policy "admins manage user roles" on public.user_roles for all using(public.is_admin()) with check(public.is_admin());
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path=public
as $$ select exists(select 1 from public.user_roles where user_id=auth.uid() and role='admin') $$;

-- Private provider token cache: RLS is enabled with no client policies; service role only.
create table if not exists public.provider_credentials(
  provider text primary key,
  access_token text,
  refresh_token text,
  expires_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.provider_credentials enable row level security;
revoke all on table public.provider_credentials from public,anon,authenticated;
grant all on table public.provider_credentials to service_role;

alter table public.product_variants add column if not exists printrove_product_id text;
alter table public.product_variants add column if not exists printrove_variant_id text;
alter table public.product_variants add column if not exists printrove_sku text;
alter table public.orders add column if not exists printrove_order_id text;
create unique index if not exists orders_printrove_order_id_unique on public.orders(printrove_order_id) where printrove_order_id is not null;

create or replace function public.confirm_payment(p_payment_id uuid,p_transaction_id text)
returns uuid language plpgsql security definer set search_path=public as $$
declare target_order uuid; current_status public.payment_state;
begin
  select order_id,status into target_order,current_status from public.payments where id=p_payment_id for update;
  if target_order is null then raise exception 'payment not found'; end if;
  if current_status='succeeded' then return target_order; end if;
  if current_status not in ('pending','processing') then raise exception 'payment is not confirmable'; end if;
  update public.payments set status='succeeded',transaction_id=p_transaction_id,verified_at=now()
    where id=p_payment_id and status in ('pending','processing');
  update public.orders set payment_status='succeeded',inventory_reserved=false,updated_at=now()
    where id=target_order and payment_status='pending';
  return target_order;
end $$;
revoke all on function public.confirm_payment(uuid,text) from public,anon,authenticated;
grant execute on function public.confirm_payment(uuid,text) to service_role;
