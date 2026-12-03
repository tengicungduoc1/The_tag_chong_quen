import { createOwnershipHandler } from './ownership.mjs';

Deno.serve(createOwnershipHandler({
  url: Deno.env.get('SUPABASE_URL'),
  anonKey: Deno.env.get('SUPABASE_ANON_KEY'),
  serviceKey: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
  authIssuer: Deno.env.get('CQ_OWNERSHIP_AUTH_ISSUER'),
  signingKey: Deno.env.get('CQ_OWNERSHIP_SIGNING_KEY_PKCS8_BASE64'),
}));
