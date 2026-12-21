-- Restore checkout stock/payment RPCs while preserving existing rows and grants.
-- Uses the tables and columns defined by the existing checkout migrations.

create or replace function public.reserve_variant_stock(p_variant_id uuid,p_quantity integer)
returns boolean
language plpgsql security definer set search_path=public
as $$
declare changed integer;
begin
  if coalesce(auth.role(),'')<>'service_role' then
    raise exception 'server authorization required';
  end if;
  if p_quantity is null or p_quantity<1 then return false; end if;

  update public.product_variants
    set stock=case when stock is null then null else stock-p_quantity end
    where id=p_variant_id and is_active and (stock is null or stock>=p_quantity);
  get diagnostics changed=row_count;
  return changed=1;
end $$;

create or replace function public.release_variant_stock(p_variant_id uuid,p_quantity integer)
returns void
language plpgsql security definer set search_path=public
as $$
begin
  if coalesce(auth.role(),'')<>'service_role' then
    raise exception 'server authorization required';
  end if;
  if p_quantity is null or p_quantity<1 then
    raise exception 'quantity must be a positive integer';
  end if;

  update public.product_variants
    set stock=case when stock is null then null else stock+p_quantity end
    where id=p_variant_id;
end $$;

create or replace function public.confirm_payment(p_payment_id uuid,p_transaction_id text)
returns uuid
language plpgsql security definer set search_path=public
as $$
declare
  target_order uuid;
  current_status public.payment_state;
  current_transaction_id text;
  order_total integer;
  required_amount integer;
  payment_amount integer;
  already_paid integer;
  order_status public.payment_state;
  next_paid integer;
begin
  if coalesce(auth.role(),'')<>'service_role' then
    raise exception 'server authorization required';
  end if;
  if p_transaction_id is not null and btrim(p_transaction_id)='' then
    raise exception 'transaction ID cannot be blank';
  end if;

  -- Serialize retries for the same payment.
  select order_id,status,transaction_id,amount_paise
    into target_order,current_status,current_transaction_id,payment_amount
    from public.payments
    where id=p_payment_id
    for update;

  if target_order is null then
    raise exception 'payment not found';
  end if;

  -- Repeated confirmation of this payment is safe. Reject a conflicting
  -- transaction ID and save a newly supplied ID if the first callback omitted it.
  if current_status='succeeded' then
    if current_transaction_id is not null
       and p_transaction_id is not null
       and current_transaction_id<>p_transaction_id then
      raise exception 'payment was already confirmed with a different transaction ID';
    end if;
    if current_transaction_id is null and p_transaction_id is not null then
      update public.payments
        set transaction_id=p_transaction_id
        where id=p_payment_id and transaction_id is null;
    end if;
    return target_order;
  end if;

  if current_status not in ('pending','processing') then
    raise exception 'payment is not confirmable';
  end if;

  -- Serialize distinct payment confirmations for one order and reject a stale
  -- second payment session after the first payment has been confirmed.
  select total_paise,deposit_required_paise,amount_paid_paise,payment_status
    into order_total,required_amount,already_paid,order_status
    from public.orders
    where id=target_order
    for update;

  if order_status is distinct from 'pending'::public.payment_state then
    raise exception 'order is not awaiting its initial payment';
  end if;
  if already_paid<>0 then
    raise exception 'order already has a recorded payment';
  end if;
  if payment_amount is distinct from required_amount then
    raise exception 'payment amount does not match required advance';
  end if;

  next_paid := already_paid + payment_amount;
  if next_paid>order_total then
    raise exception 'payment would exceed the order total';
  end if;

  -- The base migration gives payments.transaction_id a unique constraint.
  update public.payments
    set status='succeeded',transaction_id=p_transaction_id,verified_at=now()
    where id=p_payment_id and status in ('pending','processing');
  update public.orders
    set amount_paid_paise=next_paid,
        payment_status=case
          when next_paid>=order_total then 'succeeded'::public.payment_state
          else 'processing'::public.payment_state
        end,
        inventory_reserved=false,
        updated_at=now()
    where id=target_order;

  return target_order;
end $$;

revoke all on function public.reserve_variant_stock(uuid,integer) from public,anon,authenticated;
grant execute on function public.reserve_variant_stock(uuid,integer) to service_role;
revoke all on function public.release_variant_stock(uuid,integer) from public,anon,authenticated;
grant execute on function public.release_variant_stock(uuid,integer) to service_role;
revoke all on function public.confirm_payment(uuid,text) from public,anon,authenticated;
grant execute on function public.confirm_payment(uuid,text) to service_role;
