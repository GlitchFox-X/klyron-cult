-- QR UPI has no server callback. Keep payment pending until an admin reconciles
-- the actual bank/merchant ledger and records the transaction reference.
alter table public.payments
  add column if not exists verification_mode text not null default 'automatic'
    check (verification_mode in ('automatic','manual')),
  add column if not exists manual_verified_by uuid references auth.users(id);


alter table public.payments enable row level security;
