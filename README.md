# KLYRØN CULT

Existing React/Vite storefront with its original visual identity, Express API, Supabase data layer and UPIPay integration.

## Run locally

1. Install dependencies: `npm install`
2. Copy `.env.example` to `.env`.
3. Add the Supabase URL, anon key and secret key. Keep the secret key server-only.
4. Run the SQL migrations in `supabase/migrations/` in filename order.
5. Start the app with `npm run dev` and open `http://localhost:5173`.
6. Check API availability at `http://localhost:8787/api/health`.

The checkout hash route shows shipping details, then an order summary, then the payment action.

## Supabase setup

The migrations provide profiles, trusted user roles, products, variants, carts, addresses, orders, payments, fulfilments, RLS, inventory RPCs, and private server-only provider token storage. Customer roles are created with their profiles. To make an admin, create the user through Supabase Auth, assign the trusted `app_metadata.role` claim to `admin`, and add the `admin` row to `public.user_roles`. The API checks both values; customer-editable metadata does not grant access. The `/#admin` route provides a separate admin sign-in screen backed by Supabase Auth.

To enable Google customer sign-in, enable Google under Supabase Auth providers and configure its OAuth client credentials in the Supabase dashboard. Add `http://localhost:5173/auth/callback`, `http://localhost:5174/auth/callback`, and your deployed `https://your-domain/auth/callback` to Supabase's Auth redirect URL allow list. Also add the callback URI shown by Supabase to the Google OAuth client's authorized redirect URIs. Google credentials stay in Supabase; the browser only calls Supabase `signInWithOAuth`.

## UPIPay payments

The official `upipay` npm package is installed and used only in the Express backend. The implementation uses its documented payment initiation, status, webhook verification and refund methods. PhonePe callbacks preserve the raw body. Paytm callbacks use form parsing and checksum verification. Payment state changes only after server-side provider status and amount checks; confirmation is idempotent.

Payment initiation remains disabled until a PhonePe Business or Paytm Business merchant account and credentials are configured in `.env`. Keep the selected environment on sandbox while contract-testing. The browser never receives merchant credentials and a redirect alone never marks an order paid.

## Printrove only

`server/printrove.ts` provides server-only token caching in the RLS-protected `provider_credentials` table. It does not send guessed token or refresh requests. Set `PRINTROVE_API_BASE_URL` and server-only access/refresh tokens after following Printrove's authenticated merchant API flow. The public Printrove help page documents token routes and says its merchant API supports designs, product listing, and order creation/confirmation.

The authenticated Printrove API reference does not expose readable request schemas in this environment. Product/design listing, order create/confirm, and status-sync requests therefore fail closed: the store will not send guessed requests or claim an order was created. A verified, paid order can be reviewed by an admin, but submission stays in `manual_required` or `submission_failed` until the authenticated schemas and variant IDs/SKUs are configured. Tracking can be updated by an authorized admin.

Before enabling automated fulfilment, configure the exact documented catalog, design, order, confirm, and status endpoints and request/response schemas from the authenticated merchant API docs; map every store variant to Printrove product and variant IDs; add sandbox credentials; then test a paid sandbox order, duplicate submission, failure, status sync, and tracking.

## Checkout and launch requirements

The browser persists the cart locally. The server validates item variants and shipping details, computes prices from Supabase, reserves available stock, creates orders with a checkout idempotency key, and stores payment attempts. Failed payments release stock; verified payments mark the order `succeeded`. Admin order acceptance is required before fulfilment.

No Supabase project, merchant credentials, Printrove credentials, or public deployment host were provided. End-to-end auth, merchant payment, and Printrove fulfilment cannot be verified until those are configured. The Netlify API rewrite still needs the deployed Express API origin in place of `YOUR_BACKEND_HOST`.
