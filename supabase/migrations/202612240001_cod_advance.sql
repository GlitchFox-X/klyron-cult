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
