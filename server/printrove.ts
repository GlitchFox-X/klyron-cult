import type { SupabaseClient } from '@supabase/supabase-js';

/**
 * Server-only token cache. Printrove's public article confirms the token and
 * refresh routes but not their field-level request/response schemas. This
 * module therefore does not make guessed auth/order requests. Supply a token
 * obtained through the merchant's documented API flow until those schemas are
 * available for contract-tested automation.
 */
export async function getPrintroveAccessToken(client: SupabaseClient): Promise<string> {
  const { data: cached, error } = await client
    .from('provider_credentials')
    .select('access_token,refresh_token,expires_at')
    .eq('provider', 'printrove')
    .maybeSingle();
  if (error) throw new Error('Printrove token storage is unavailable; apply the latest Supabase migration.');
  const expiry = cached?.expires_at ? Date.parse(cached.expires_at) : 0;
  if (cached?.access_token && expiry > Date.now() + 5 * 60_000) return cached.access_token;

  const token = process.env.PRINTROVE_ACCESS_TOKEN;
  if (!token) {
    if (cached?.refresh_token || process.env.PRINTROVE_REFRESH_TOKEN) {
      throw new Error('Printrove token needs refresh; the authenticated refresh request schema is not available for safe automation.');
    }
    throw new Error('Set a server-only PRINTROVE_ACCESS_TOKEN after following Printrove merchant API authentication.');
  }
  const refreshToken = process.env.PRINTROVE_REFRESH_TOKEN || cached?.refresh_token || null;
  const configuredExpiry = process.env.PRINTROVE_TOKEN_EXPIRES_AT;
  const expiresAt = configuredExpiry && Number.isFinite(Date.parse(configuredExpiry))
    ? new Date(configuredExpiry).toISOString()
    : new Date(Date.now() + 365 * 24 * 60 * 60 * 1000).toISOString();
  const { error: saveError } = await client.from('provider_credentials').upsert({
    provider: 'printrove', access_token: token, refresh_token: refreshToken,
    expires_at: expiresAt, updated_at: new Date().toISOString(),
  }, { onConflict: 'provider' });
  if (saveError) throw new Error('Printrove token could not be cached securely.');
  return token;
}

/** Do not create or confirm Printrove orders without the authenticated schemas. */
export function printroveOrderContractUnavailable(): never {
  throw new Error('Printrove order submission is blocked until authenticated API order and confirm schemas are available.');
}
