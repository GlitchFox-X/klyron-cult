-- Guarded one-time Supabase SQL Editor setup for KLYRON checkout.
-- This script is intentionally transactional and aborts if app tables, migration
-- history entries, product-image storage policies, or the image bucket already
-- exist. If it aborts, do not remove the guard; inspect existing schema first.
-- Manual SQL Editor execution does not automatically register Supabase CLI
-- migration history. Do not later run `supabase db push` without reconciling it.
begin;

do $$
declare
  existing_tables text[];
  applied_count integer := 0;
begin
  select array_agg(c.relname order by c.relname)
    into existing_tables
    from pg_class c
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public'
      and c.relkind in ('r','p')
      and c.relname = any(array[
        'profiles','categories','collections','products','product_variants',
        'addresses','carts','cart_items','orders','order_items','payments',
        'fulfilments','coupons','reviews','newsletter_subscribers','store_settings',
        'user_roles','provider_credentials'
      ]);
  if existing_tables is not null then
    raise exception 'Checkout tables already exist (%). Stop and inspect before applying.', array_to_string(existing_tables, ', ');
  end if;

  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute 'select count(*) from supabase_migrations.schema_migrations where version = any($1)'
      into applied_count using array['202612200001','202612210002','202612220001','202612230001','202612240001'];
    if applied_count > 0 then
      raise exception 'One or more checkout migration versions are already recorded. Stop and inspect migration history.';
    end if;
  end if;

  if exists(select 1 from storage.buckets where id='product-images') then
    raise exception 'The product-images bucket already exists. Inspect its privacy and policies before continuing.';
  end if;
  if exists(select 1 from pg_policies where schemaname='storage' and tablename='objects'
            and (coalesce(qual,'') || ' ' || coalesce(with_check,'')) ilike '%product-images%') then
    raise exception 'Storage policies already reference product-images. Inspect them before continuing.';
  end if;
  if to_regprocedure('public.is_admin()') is not null then
    raise exception 'public.is_admin() already exists. Inspect existing authorization functions before continuing.';
  end if;
end $$;

-- ===== 202612200001_watchme.sql =====
create extension if not exists pgcrypto;
create type public.payment_state as enum ('pending','processing','succeeded','failed','refunded');
create type public.fulfilment_state as enum ('not_submitted','manual_required','submitting','submitted','submission_failed','processing','shipped','delivered','cancelled');
create table public.profiles(id uuid primary key references auth.users(id) on delete cascade, full_name text, phone text, role text not null default 'customer' check(role in ('customer','admin')), created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.categories(id uuid primary key default gen_random_uuid(), name text not null unique, slug text not null unique, created_at timestamptz not null default now());
create table public.collections(id uuid primary key default gen_random_uuid(), name text not null unique, slug text not null unique, description text, created_at timestamptz not null default now());
create table public.products(id uuid primary key default gen_random_uuid(), name text not null, slug text not null unique, description text not null default '', price_paise integer not null check(price_paise>=0), compare_at_paise integer check(compare_at_paise>=price_paise), category_id uuid references public.categories(id) on delete set null, collection_id uuid references public.collections(id) on delete set null, color text not null default '', images text[] not null default '{}', is_active boolean not null default true, is_new boolean not null default false, is_bestseller boolean not null default false, created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.product_variants(id uuid primary key default gen_random_uuid(), product_id uuid not null references public.products(id) on delete cascade, size text not null, color text not null default '', stock integer check(stock>=0), qikink_product_id text, qikink_variant_id text, qikink_sku text, is_active boolean not null default true, created_at timestamptz not null default now(), unique(product_id,size,color));
create table public.addresses(id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id) on delete cascade, full_name text not null, phone text not null, address1 text not null, address2 text, city text not null, state text not null, pincode text not null, is_default boolean not null default false, created_at timestamptz not null default now());
create table public.carts(id uuid primary key default gen_random_uuid(), user_id uuid unique references public.profiles(id) on delete cascade, session_id text unique, created_at timestamptz not null default now(), updated_at timestamptz not null default now(), check(user_id is not null or session_id is not null));
create table public.cart_items(id uuid primary key default gen_random_uuid(), cart_id uuid not null references public.carts(id) on delete cascade, variant_id uuid not null references public.product_variants(id), quantity integer not null check(quantity between 1 and 99), created_at timestamptz not null default now(), unique(cart_id,variant_id));
create table public.orders(id uuid primary key default gen_random_uuid(), checkout_key text unique, user_id uuid references public.profiles(id) on delete set null, email text not null, name text not null, phone text not null, shipping_address jsonb not null, total_paise integer not null check(total_paise>=0), payment_status public.payment_state not null default 'pending', admin_status text not null default 'pending_review' check(admin_status in ('pending_review','accepted','rejected')), inventory_reserved boolean not null default true, fulfilment_status public.fulfilment_state not null default 'not_submitted', qikink_order_id text, tracking_number text, tracking_url text, customer_note text, admin_note text, created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.order_items(id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id) on delete cascade, product_id uuid references public.products(id) on delete set null, variant_id uuid references public.product_variants(id) on delete set null, product_name text not null, size text not null, color text not null default '', unit_price_paise integer not null check(unit_price_paise>=0), quantity integer not null check(quantity>0), created_at timestamptz not null default now());
create table public.payments(id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id) on delete cascade, provider text not null, provider_reference text not null unique, transaction_id text unique, amount_paise integer not null check(amount_paise>=0), status public.payment_state not null default 'pending', payment_url text, verified_at timestamptz, raw_event jsonb, created_at timestamptz not null default now());
create table public.fulfilments(id uuid primary key default gen_random_uuid(), order_id uuid not null unique references public.orders(id) on delete cascade, provider text not null, provider_order_id text unique, status text not null default 'queued', tracking_number text, tracking_url text, request_payload jsonb, last_response jsonb, last_synced_at timestamptz, retry_count integer not null default 0, created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.coupons(id uuid primary key default gen_random_uuid(), code text not null unique, discount_type text not null check(discount_type in ('percent','fixed')), discount_value integer not null check(discount_value>0), minimum_paise integer not null default 0, max_uses integer, uses integer not null default 0, starts_at timestamptz, expires_at timestamptz, is_active boolean not null default true, created_at timestamptz not null default now());
create table public.reviews(id uuid primary key default gen_random_uuid(), product_id uuid not null references public.products(id) on delete cascade, user_id uuid references public.profiles(id) on delete set null, author_name text not null, rating smallint not null check(rating between 1 and 5), body text not null, is_approved boolean not null default false, created_at timestamptz not null default now());
create table public.newsletter_subscribers(id uuid primary key default gen_random_uuid(), email text not null unique, is_active boolean not null default true, created_at timestamptz not null default now());
create table public.store_settings(setting_key text primary key, setting_value text not null, updated_at timestamptz not null default now());
insert into public.store_settings(setting_key,setting_value) values('active_pod_provider','manual') on conflict(setting_key) do nothing;
create index orders_user_created on public.orders(user_id,created_at desc); create index orders_email on public.orders(lower(email)); create index orders_payment_status on public.orders(payment_status); create index orders_fulfilment_status on public.orders(fulfilment_status); create index product_variants_product on public.product_variants(product_id); create index order_items_order on public.order_items(order_id); create index payments_order on public.payments(order_id); create unique index payments_one_open_per_order on public.payments(order_id) where status in ('pending','processing'); create index reviews_product on public.reviews(product_id) where is_approved;
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from public.profiles where id=auth.uid() and role='admin') $$;
create or replace function public.protect_profile_role() returns trigger language plpgsql security definer set search_path=public as $$ begin if new.role is distinct from old.role and not public.is_admin() then raise exception 'Only administrators may change profile roles'; end if; return new; end $$;
create trigger protect_profile_role before update on public.profiles for each row execute function public.protect_profile_role();
create or replace function public.create_customer_profile() returns trigger language plpgsql security definer set search_path=public as $$ begin insert into public.profiles(id,full_name) values(new.id,coalesce(new.raw_user_meta_data->>'full_name','')) on conflict(id) do nothing; return new; end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.create_customer_profile();
create or replace function public.reserve_variant_stock(p_variant_id uuid,p_quantity integer) returns boolean language plpgsql security definer set search_path=public as $$ declare changed integer; begin if coalesce(auth.role(),'')<>'service_role' then raise exception 'server authorization required'; end if; if p_quantity<1 then return false; end if; update public.product_variants set stock=case when stock is null then null else stock-p_quantity end where id=p_variant_id and is_active and (stock is null or stock>=p_quantity); get diagnostics changed=row_count; return changed=1; end $$;
create or replace function public.release_variant_stock(p_variant_id uuid,p_quantity integer) returns void language plpgsql security definer set search_path=public as $$ begin if coalesce(auth.role(),'')<>'service_role' then raise exception 'server authorization required'; end if; update public.product_variants set stock=case when stock is null then null else stock+p_quantity end where id=p_variant_id; end $$;
revoke all on function public.reserve_variant_stock(uuid,integer) from public,anon,authenticated; grant execute on function public.reserve_variant_stock(uuid,integer) to service_role; revoke all on function public.release_variant_stock(uuid,integer) from public,anon,authenticated; grant execute on function public.release_variant_stock(uuid,integer) to service_role;
alter table public.profiles enable row level security; alter table public.categories enable row level security; alter table public.collections enable row level security; alter table public.products enable row level security; alter table public.product_variants enable row level security; alter table public.addresses enable row level security; alter table public.carts enable row level security; alter table public.cart_items enable row level security; alter table public.orders enable row level security; alter table public.order_items enable row level security; alter table public.payments enable row level security; alter table public.fulfilments enable row level security; alter table public.coupons enable row level security; alter table public.reviews enable row level security; alter table public.newsletter_subscribers enable row level security; alter table public.store_settings enable row level security;
create policy "profile own or admin read" on public.profiles for select using(id=auth.uid() or public.is_admin()); create policy "profile own update" on public.profiles for update using(id=auth.uid()) with check(id=auth.uid()); create policy "admin manages profiles" on public.profiles for all using(public.is_admin()) with check(public.is_admin());
create policy "public reads active products" on public.products for select using(is_active or public.is_admin()); create policy "admins manage products" on public.products for all using(public.is_admin()) with check(public.is_admin()); create policy "public reads categories" on public.categories for select using(true); create policy "admins manage categories" on public.categories for all using(public.is_admin()) with check(public.is_admin()); create policy "public reads collections" on public.collections for select using(true); create policy "admins manage collections" on public.collections for all using(public.is_admin()) with check(public.is_admin()); create policy "public reads active variants" on public.product_variants for select using(is_active or public.is_admin()); create policy "admins manage variants" on public.product_variants for all using(public.is_admin()) with check(public.is_admin());
create policy "owners manage addresses" on public.addresses for all using(user_id=auth.uid() or public.is_admin()) with check(user_id=auth.uid() or public.is_admin()); create policy "owners manage carts" on public.carts for all using(user_id=auth.uid() or public.is_admin()) with check(user_id=auth.uid() or public.is_admin()); create policy "owners manage cart items" on public.cart_items for all using(exists(select 1 from public.carts c where c.id=cart_id and (c.user_id=auth.uid() or public.is_admin()))) with check(exists(select 1 from public.carts c where c.id=cart_id and (c.user_id=auth.uid() or public.is_admin())));
create policy "customers read own orders" on public.orders for select using(user_id=auth.uid() or public.is_admin()); create policy "admins manage orders" on public.orders for all using(public.is_admin()) with check(public.is_admin()); create policy "customers read own order items" on public.order_items for select using(exists(select 1 from public.orders o where o.id=order_id and (o.user_id=auth.uid() or public.is_admin()))); create policy "admins manage order items" on public.order_items for all using(public.is_admin()) with check(public.is_admin()); create policy "customers read own payments" on public.payments for select using(exists(select 1 from public.orders o where o.id=order_id and (o.user_id=auth.uid() or public.is_admin()))); create policy "admins read payments" on public.payments for select using(public.is_admin()); create policy "customers read own fulfilments" on public.fulfilments for select using(exists(select 1 from public.orders o where o.id=order_id and (o.user_id=auth.uid() or public.is_admin()))); create policy "admins manage fulfilments" on public.fulfilments for all using(public.is_admin()) with check(public.is_admin());
create policy "public reads active coupons" on public.coupons for select using(is_active); create policy "admins manage coupons" on public.coupons for all using(public.is_admin()) with check(public.is_admin()); create policy "public reads approved reviews" on public.reviews for select using(is_approved or public.is_admin()); create policy "users submit reviews" on public.reviews for insert with check(user_id=auth.uid()); create policy "admins manage reviews" on public.reviews for all using(public.is_admin()) with check(public.is_admin()); create policy "admins manage subscribers" on public.newsletter_subscribers for all using(public.is_admin()) with check(public.is_admin());
create policy "admins manage store settings" on public.store_settings for all using(public.is_admin()) with check(public.is_admin());
-- Order, payment state transitions and newsletter inserts are server-only; no anonymous write policies.
insert into storage.buckets(id,name,public) values('product-images','product-images',true) on conflict(id) do update set public=true;
create policy "public can view product images" on storage.objects for select using(bucket_id='product-images');
create policy "admins upload product images" on storage.objects for insert with check(bucket_id='product-images' and public.is_admin());
create policy "admins update product images" on storage.objects for update using(bucket_id='product-images' and public.is_admin()) with check(bucket_id='product-images' and public.is_admin());
create policy "admins delete product images" on storage.objects for delete using(bucket_id='product-images' and public.is_admin());
insert into public.categories(name,slug) values ('Hoodies','hoodies'),('Tees','tees'),('Jerseys','jerseys'),('Bottoms','bottoms'),('Accessories','accessories') on conflict(slug) do nothing;
insert into public.collections(name,slug,description) values ('VOID','void','The quiet after.'),('AWAKEN','awaken','Becoming something else.'),('RESPAWN','respawn','Every end is a start.') on conflict(slug) do nothing;
insert into public.products(name,slug,description,price_paise,compare_at_paise,category_id,collection_id,color,images,is_active,is_new,is_bestseller) values
('AFTER HOURS HOODIE','vm-01','A heavyweight 400 GSM cotton fleece hoodie with a relaxed, dropped shoulder fit. Designed for late nights and alternate realities.',249900,299900,(select id from public.categories where slug='hoodies'),(select id from public.collections where slug='void'),'Washed Black',array['https://images.unsplash.com/photo-1556821840-3a63f95609a7?auto=format&fit=crop&w=1000&q=85','https://images.unsplash.com/photo-1578681994506-b8f463449011?auto=format&fit=crop&w=1000&q=85'],true,false,true),
('GHOST SIGNAL TEE','aw-02','Premium 240 GSM cotton, oversized cut and original signal artwork. A quiet piece with a frequency of its own.',129900,null,(select id from public.categories where slug='tees'),(select id from public.collections where slug='awaken'),'Bone',array['https://images.unsplash.com/photo-1521572163474-6864f9cf17ab?auto=format&fit=crop&w=1000&q=85'],true,true,false),
('SECOND LIFE JERSEY','rs-03','Game day uniform for your own story. Airy technical mesh, embroidered insignia and a relaxed street fit.',219900,null,(select id from public.categories where slug='jerseys'),(select id from public.collections where slug='respawn'),'Carbon',array['https://images.unsplash.com/photo-1574629810360-7efbbe195018?auto=format&fit=crop&w=1000&q=85'],true,false,false),
('STATIC CARGO PANT','vm-04','Utility silhouette with articulated knees, adjustable hems and enough room for wherever the night goes.',279900,null,(select id from public.categories where slug='bottoms'),(select id from public.collections where slug='void'),'Black',array['https://images.unsplash.com/photo-1517438476312-10d79c077509?auto=format&fit=crop&w=1000&q=85'],true,false,false),
('ORBITAL LONGSLEEVE','aw-05','A long sleeve layer for the in-between seasons. Soft cotton jersey with a subtle orbital chest mark.',169900,null,(select id from public.categories where slug='tees'),(select id from public.collections where slug='awaken'),'Chalk',array['https://images.unsplash.com/photo-1618354691373-d851c5c3a990?auto=format&fit=crop&w=1000&q=85'],true,true,false),
('CHECKPOINT CAP','rs-06','Six panel cotton twill cap with a curved brim, adjustable back and embroidered checkpoint icon.',99900,null,(select id from public.categories where slug='accessories'),(select id from public.collections where slug='respawn'),'Black / Violet',array['https://images.unsplash.com/photo-1588850561407-ed78c282e89b?auto=format&fit=crop&w=1000&q=85'],true,false,false),
('NIGHT SHIFT CREW','vm-07','The everyday uniform, made less ordinary. Brushed fleece, clean construction, original KLYRØN CULT artwork.',229900,null,(select id from public.categories where slug='hoodies'),(select id from public.collections where slug='void'),'Ash',array['https://images.unsplash.com/photo-1578768079052-aa76e52ff62e?auto=format&fit=crop&w=1000&q=85'],true,false,false),
('PORTAL GRAPHIC TEE','aw-08','A portal to your next obsession. Original abstract artwork screen printed on a substantial cotton blank.',139900,null,(select id from public.categories where slug='tees'),(select id from public.collections where slug='awaken'),'Black',array['https://images.unsplash.com/photo-1583743814966-8936f5b7be1a?auto=format&fit=crop&w=1000&q=85'],true,false,false) on conflict(slug) do nothing;
insert into public.product_variants(product_id,size,color,is_active) select p.id,s.size,p.color,true from public.products p cross join lateral unnest(case when p.slug='rs-06' then array['One Size'] else array['S','M','L','XL','XXL'] end) as s(size) where p.slug in ('vm-01','aw-02','rs-03','vm-04','aw-05','rs-06','vm-07','aw-08') on conflict(product_id,size,color) do nothing;

-- ===== 202612210002_checkout_fulfilment.sql =====
-- Safe upgrades for projects that already applied the first migration.
alter table public.orders add column if not exists checkout_key text unique;
alter table public.orders add column if not exists inventory_reserved boolean not null default true;
alter type public.fulfilment_state add value if not exists 'manual_required';
create table if not exists public.store_settings(setting_key text primary key,setting_value text not null,updated_at timestamptz not null default now());
alter table public.store_settings enable row level security;
drop policy if exists "admins manage store settings" on public.store_settings;
create policy "admins manage store settings" on public.store_settings for all using(public.is_admin()) with check(public.is_admin());
insert into public.store_settings(setting_key,setting_value) values('active_pod_provider','manual') on conflict(setting_key) do nothing;
create or replace function public.reserve_variant_stock(p_variant_id uuid,p_quantity integer) returns boolean language plpgsql security definer set search_path=public as $$ declare changed integer; begin if coalesce(auth.role(),'')<>'service_role' then raise exception 'server authorization required'; end if; if p_quantity<1 then return false; end if; update public.product_variants set stock=case when stock is null then null else stock-p_quantity end where id=p_variant_id and is_active and (stock is null or stock>=p_quantity); get diagnostics changed=row_count; return changed=1; end $$;
create or replace function public.release_variant_stock(p_variant_id uuid,p_quantity integer) returns void language plpgsql security definer set search_path=public as $$ begin if coalesce(auth.role(),'')<>'service_role' then raise exception 'server authorization required'; end if; update public.product_variants set stock=case when stock is null then null else stock+p_quantity end where id=p_variant_id; end $$;
revoke all on function public.reserve_variant_stock(uuid,integer) from public,anon,authenticated;
grant execute on function public.reserve_variant_stock(uuid,integer) to service_role;
revoke all on function public.release_variant_stock(uuid,integer) from public,anon,authenticated;
grant execute on function public.release_variant_stock(uuid,integer) to service_role;
insert into storage.buckets(id,name,public) values('product-images','product-images',true) on conflict(id) do update set public=true;
drop policy if exists "public can view product images" on storage.objects;
drop policy if exists "admins upload product images" on storage.objects;
drop policy if exists "admins update product images" on storage.objects;
drop policy if exists "admins delete product images" on storage.objects;
create policy "public can view product images" on storage.objects for select using(bucket_id='product-images');
create policy "admins upload product images" on storage.objects for insert with check(bucket_id='product-images' and public.is_admin());
create policy "admins update product images" on storage.objects for update using(bucket_id='product-images' and public.is_admin()) with check(bucket_id='product-images' and public.is_admin());
create policy "admins delete product images" on storage.objects for delete using(bucket_id='product-images' and public.is_admin());

-- ===== 202612220001_critical_ecommerce.sql =====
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

-- ===== 202612230001_manual_upi_verification.sql =====
-- QR UPI has no server callback. Keep payment pending until an admin reconciles
-- the actual bank/merchant ledger and records the transaction reference.
alter table public.payments
  add column if not exists verification_mode text not null default 'automatic'
    check (verification_mode in ('automatic','manual')),
  add column if not exists manual_verified_by uuid references auth.users(id);


alter table public.payments enable row level security;

-- ===== 202612240001_cod_advance.sql =====
-- COD orders collect a server-calculated 20% UPI advance. The remaining
-- balance is explicitly recorded as cash due at delivery.
alter table public.orders
  add column if not exists payment_method text not null default 'upi'
    check (payment_method in ('upi','cod')),
  add column if not exists deposit_required_paise integer not null default 0
    check (deposit_required_paise >= 0),
  add column if not exists amount_paid_paise integer not null default 0
    check (amount_paid_paise >= 0),
  add column if not exists cash_due_paise integer not null default 0
    check (cash_due_paise >= 0);

update public.orders
set deposit_required_paise = total_paise,
    amount_paid_paise = case when payment_status = 'succeeded' then total_paise else 0 end,
    cash_due_paise = 0
where deposit_required_paise = 0;

create or replace function public.confirm_payment(p_payment_id uuid,p_transaction_id text)
returns uuid language plpgsql security definer set search_path=public as $$
declare
  target_order uuid;
  current_status public.payment_state;
  payment_amount integer;
  order_total integer;
  required_amount integer;
  already_paid integer;
  next_paid integer;
begin
  select order_id,status,amount_paise
    into target_order,current_status,payment_amount
    from public.payments where id=p_payment_id for update;
  if target_order is null then raise exception 'payment not found'; end if;
  if current_status='succeeded' then return target_order; end if;
  if current_status not in ('pending','processing') then raise exception 'payment is not confirmable'; end if;

  select total_paise,deposit_required_paise,amount_paid_paise
    into order_total,required_amount,already_paid
    from public.orders where id=target_order for update;
  if payment_amount <> required_amount then raise exception 'payment amount does not match required advance'; end if;
  next_paid := already_paid + payment_amount;

  update public.payments set status='succeeded',transaction_id=p_transaction_id,verified_at=now()
    where id=p_payment_id and status in ('pending','processing');
  update public.orders
    set amount_paid_paise=next_paid,
        payment_status=case when next_paid >= order_total then 'succeeded'::public.payment_state else 'processing'::public.payment_state end,
        inventory_reserved=false,
        updated_at=now()
    where id=target_order;
  return target_order;
end $$;
revoke all on function public.confirm_payment(uuid,text) from public,anon,authenticated;
grant execute on function public.confirm_payment(uuid,text) to service_role;

commit;
