const ecdsa = { name: 'ECDSA', hash: 'SHA-256' };
const p256 = { name: 'ECDSA', namedCurve: 'P-256' };
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const deviceHex = /^[0-9a-f]{64}$/;
const envelopeHex = /^[0-9a-f]{330}$/;
const publicHex = /^04[0-9a-f]{128}$/;
const bodyHex = /^[0-9a-f]{200}$/;
const ackDomain = new TextEncoder().encode('cq4-ack-v1');
const monitorDomain = new TextEncoder().encode('cq-monitor-v1');
const vehicleDomain = new TextEncoder().encode('cq-vehicle-v1');
const incomingKind = { proof: 2, finish: 4, ack: 6 };
const outgoingKind = { challenge: 1, ticket: 3, commit: 5 };
const errors = {
  invalid_request: 400, unauthenticated: 401, forbidden: 403, invalid_proof: 403, unprovisioned: 403,
  not_found: 403, claim_conflict: 409, stale_generation: 409, stale_config: 409, challenge_expired: 409,
  report_conflict: 409, rate_limited: 429, unavailable: 503,
};
const headers = {
  'access-control-allow-origin': '*', 'access-control-allow-methods': 'POST, OPTIONS',
  'access-control-allow-headers': 'authorization, apikey, content-type, x-client-info, x-supabase-api-version',
  'cache-control': 'no-store',
};
const json = (body, status = 200) => Response.json(body, { status, headers });
const failure = (code) => Object.hasOwn(errors, code) ? json({ error: code }, errors[code]) : json({ error: 'unavailable' }, 503);
const hex = (bytes) => Array.from(bytes, (value) => value.toString(16).padStart(2, '0')).join('');
const unhex = (value) => Uint8Array.from(value.match(/../g), (byte) => parseInt(byte, 16));
const validHex = (value, pattern) => typeof value === 'string' && pattern.test(value);
const validGeneration = (value) => Number.isInteger(value) && value >= 1 && value <= 0x7fff_ffff;

async function readBody(req) {
  if (!req.body) return null;
  const stream = req.body.getReader();
  const raw = new Uint8Array(2048);
  let length = 0;
  try {
    for (;;) {
      const { value, done } = await stream.read();
      if (done) return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(raw.subarray(0, length)));
      if (length + value.length > raw.length) {
        await stream.cancel();
        return null;
      }
      raw.set(value, length);
      length += value.length;
    }
  } catch {
    return null;
  } finally {
    stream.releaseLock();
  }
}

export function createOwnershipHandler({ url, anonKey, serviceKey, signingKey, authIssuer, request = fetch }) {
  const signer = (async () => {
    if (!signingKey) return null;
    const der = Uint8Array.from(atob(signingKey), (byte) => byte.charCodeAt(0));
    return crypto.subtle.importKey('pkcs8', der, p256, false, ['sign']);
  })().catch(() => null);
  const endpoint = url?.replace(/\/$/, '');
  const issuer = authIssuer || `${endpoint}/auth/v1`;
  async function rpc(name, params) {
    const res = await request(`${endpoint}/rest/v1/rpc/${name}`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(8000), body: JSON.stringify(params),
      headers: { apikey: serviceKey, authorization: `Bearer ${serviceKey}`, 'content-type': 'application/json' },
    });
    if (!res.ok) return { error: res.status === 429 ? 'rate_limited' : 'unavailable' };
    return res.json();
  }

  return async (req) => {
    if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers });
    if (req.method !== 'POST') return failure('invalid_request');
    const token = req.headers.get('authorization');
    const jwt = token && token.length <= 8192 && /^Bearer [\w-]+\.([\w-]+)\.[\w-]+$/i.exec(token);
    if (!jwt) return failure('unauthenticated');
    const input = await readBody(req);
    if (!input || typeof input.op !== 'string') return failure('invalid_request');
    const { op, device, generation, tag_id: tagId, envelope } = input;
    const args = { p_op: op };
    const vehicle = op === 'cqv_begin' || op === 'cqv_finish';
    const cq3 = vehicle || ['cq3_begin', 'cq3_finish', 'cq3_remove'].includes(op);
    const monitor = op === 'cqv_monitor_ack';
    const ack = monitor || op === 'cq4_ack';
    const history = op === 'cq4_history';
    let bytes;
    if (cq3) {
      args.p_op = op.slice(4);
      if (args.p_op === 'remove') {
        if (!validHex(tagId, uuid)) return failure('invalid_request');
        args.p_tag_id = tagId;
      } else {
        if (!validHex(input.public_key, publicHex)) return failure('invalid_request');
        args.p_public_key = input.public_key;
        if (args.p_op === 'begin') {
          if (!validGeneration(generation)) return failure('invalid_request');
          args.p_generation = generation;
        } else {
          if (!validHex(input.proof, vehicle ? /^[0-9a-f]{336}$/ : /^(?:[0-9a-f]{304}|[0-9a-f]{336})$/)) return failure('invalid_request');
          bytes = unhex(input.proof);
          args.p_generation = new DataView(bytes.buffer).getUint32(36);
          if (!validGeneration(args.p_generation)) return failure('invalid_request');
        }
      }
    } else if (ack) {
      if (!validHex(tagId, uuid) || !validHex(input.ack, /^[0-9a-f]{136}$/)) return failure('invalid_request');
      bytes = unhex(input.ack);
    } else if (history) {
      if (!validHex(tagId, uuid) || input.report?.length !== 184 || !validHex(input.report, /^43515231[0-9a-f]{176}$/)) {
        return failure('invalid_request');
      }
      bytes = unhex(input.report);
    } else if (op === 'begin') {
      if (!validHex(device, deviceHex) || !validGeneration(generation)) return failure('invalid_request');
      Object.assign(args, { p_device: device, p_generation: generation, p_entropy: hex(crypto.getRandomValues(new Uint8Array(64))) });
    } else if (op === 'remove') {
      if (!validHex(tagId, uuid)) return failure('invalid_request');
      args.p_tag_id = tagId;
    } else if (Object.hasOwn(incomingKind, op)) {
      if (!validHex(envelope, envelopeHex)) return failure('invalid_request');
      bytes = unhex(envelope);
      const gen = new DataView(bytes.buffer).getUint32(33);
      if (bytes[0] !== incomingKind[op] || !validGeneration(gen)) return failure('invalid_request');
      Object.assign(args, { p_device: envelope.slice(2, 66), p_generation: gen, p_body: envelope.slice(2, 202) });
    } else {
      return failure('invalid_request');
    }

    try {
      const needsSigner = !cq3 && !ack && !history;
      const key = needsSigner ? await signer : null;
      if (!endpoint || !anonKey || !serviceKey || (needsSigner && !key)) return failure('unavailable');
      const auth = await request(`${endpoint}/auth/v1/user`, {
        method: 'GET', redirect: 'error', signal: AbortSignal.timeout(8000),
        headers: { apikey: anonKey, authorization: token },
      });
      if ([400, 401, 403].includes(auth.status)) return failure('unauthenticated');
      if (auth.status === 429) return failure('rate_limited');
      if (!auth.ok) return failure('unavailable');
      const user = await auth.json();
      // Claims are trusted only after Auth validates this exact bearer token.
      let claims;
      try {
        claims = JSON.parse(atob(jwt[1].replace(/-/g, '+').replace(/_/g, '/')));
      } catch {
        return failure('unauthenticated');
      }
      if (!validHex(user?.id, uuid) || claims?.iss !== issuer || claims.sub !== user.id
        || claims.role !== 'authenticated' || user.role !== 'authenticated') return failure('unauthenticated');
      const providers = user.app_metadata?.providers;
      const identities = user.identities;
      if (user.app_metadata?.provider !== 'google' || !Array.isArray(providers) || providers.length !== 1 || providers[0] !== 'google'
        || !Array.isArray(identities) || !identities.length || !identities.every(identity => identity?.provider === 'google')
        || !Array.isArray(claims.amr) || !claims.amr.some(entry => ['oauth', 'oidc'].includes(entry?.method))) return failure('forbidden');
      args.p_owner = user.id;
      if (history) {
        const target = { p_owner: user.id, p_tag_id: tagId };
        const identity = await rpc('cq4_history_key', target);
        if (identity?.error) return failure(identity.error);
        if (!validHex(identity?.public_key, publicHex)) return failure('unavailable');
        const deviceKey = await crypto.subtle.importKey('raw', unhex(identity.public_key), p256, false, ['verify']).catch(() => null);
        if (!deviceKey || !await crypto.subtle.verify(ecdsa, deviceKey, bytes.subarray(28), bytes.subarray(0, 28))) {
          return failure('invalid_proof');
        }
        const result = await rpc('cq4_history_commit', { ...target, p_public_key: identity.public_key, p_report: input.report });
        if (result?.error) return failure(result.error);
        if (result?.step === 'recorded' && typeof result.received_at === 'string') {
          return json({ step: 'recorded', received_at: result.received_at });
        }
        return failure('unavailable');
      }
      if (ack) {
        const target = { p_owner: user.id, p_tag_id: tagId };
        const snapshot = await rpc(monitor ? 'cqv_monitor_snapshot' : 'cq4_ack_snapshot', target);
        if (snapshot?.error) return failure(snapshot.error);
        const expected = monitor ? snapshot?.version : snapshot?.desired_version;
        if (!validHex(snapshot?.public_key, publicHex) || !validHex(snapshot?.token, /^[0-9a-f]{32}$/)
          || /^0+$/.test(snapshot.token) || !validHex(snapshot.config, monitor ? /^[0-9a-f]{40}$/ : /^[0-9a-f]{48}$/)
          || !Number.isInteger(expected) || expected < 1 || expected > 0xffff_ffff) return failure('unavailable');
        const version = new DataView(bytes.buffer).getUint32(0, true);
        if (version !== expected || input.ack.slice(0, 8) !== snapshot.config.slice(0, 8)) {
          return failure('stale_config');
        }
        const deviceKey = await crypto.subtle.importKey('raw', unhex(snapshot.public_key), p256, false, ['verify']).catch(() => null);
        const message = new Uint8Array([...(monitor ? monitorDomain : ackDomain), ...unhex(snapshot.token), ...unhex(snapshot.config)]);
        if (!deviceKey || !await crypto.subtle.verify(ecdsa, deviceKey, bytes.subarray(4), message)) return failure('invalid_proof');
        const result = await rpc(monitor ? 'cqv_monitor_commit' : 'cq4_ack_commit', {
          ...target, ...(!monitor && { p_version: version }), p_config: snapshot.config,
        });
        if (result?.error) return failure(result.error);
        if (result?.step === 'applied' && result.version === version) return json({ step: 'applied', version });
        return failure('unavailable');
      }
      if (cq3) {
        if (args.p_op !== 'remove') {
          const raw = unhex(args.p_public_key);
          const deviceKey = await crypto.subtle.importKey('raw', raw, p256, false, ['verify']).catch(() => null);
          if (!deviceKey) return failure('invalid_proof');
          const device = hex(new Uint8Array(await crypto.subtle.digest('SHA-256', raw)));
          const prefix = '43513301' + device + args.p_generation.toString(16).padStart(8, '0') + user.id.replaceAll('-', '');
          if (args.p_op === 'begin') {
            args.p_body = prefix + hex(crypto.getRandomValues(new Uint8Array(32)));
          } else {
            const body = bytes.subarray(0, 88);
            const cap = bytes.subarray(152);
            if (cap.length && !cap.some(value => value !== 0)) return failure('invalid_proof');
            args.p_body = hex(body);
            if (!args.p_body.startsWith(prefix) || !(await crypto.subtle.verify(
              ecdsa, deviceKey, bytes.subarray(88, 152), cap.length ? new Uint8Array([...body, ...cap, ...(vehicle ? vehicleDomain : [])]) : body,
            ))) return failure('invalid_proof');
            if (cap.length) args.p_cap = hex(cap);
          }
        }
        const result = vehicle
          ? await rpc('cqv_claim', { ...args, p_cap: args.p_cap ?? null })
          : await rpc(args.p_cap ? 'cq4_claim' : 'cq3_claim', args);
        if (result?.error) return failure(result.error);
        if (args.p_op === 'begin' && result?.step === 'challenge') return json({ step: 'challenge', challenge: args.p_body });
        if (args.p_op === 'finish' && result?.step === 'linked' && validHex(result.tag_id, uuid)) return json({ step: 'linked', tag_id: result.tag_id });
        if (args.p_op === 'remove' && result?.step === 'removed') return json({ step: 'removed' });
        return failure('unavailable');
      }
      if (bytes) {
        const publicKey = await rpc('cq_claim_key', { p_device: args.p_device });
        if (publicKey === null) return failure('unprovisioned');
        if (publicKey?.error) return failure(publicKey.error);
        if (!validHex(publicKey, publicHex)) return failure('unavailable');
        const key = await crypto.subtle.importKey('raw', unhex(publicKey), p256, false, ['verify']).catch(() => null);
        if (!key) return failure('unprovisioned');
        if (!await crypto.subtle.verify(ecdsa, key, bytes.subarray(101), bytes.subarray(0, 101))) return failure('invalid_proof');
      }
      const result = await rpc('cq_claim', args);
      if (result?.error) return failure(result.error);
      const step = result?.step;
      if (op === 'ack' && step === 'linked' || op === 'remove' && step === 'removed') return json({ step });
      if (!(op === 'begin' && Object.hasOwn(outgoingKind, step) || op === 'proof' && step === 'ticket' || op === 'finish' && step === 'commit')) {
        return failure('unavailable');
      }
      if (!validHex(result.body, bodyHex) || !result.body.startsWith(args.p_device) || (args.p_body && args.p_body !== result.body)
        || parseInt(result.body.slice(64, 72), 16) !== args.p_generation) return failure('unavailable');
      const payload = unhex(`0${outgoingKind[step]}${result.body}`);
      const sig = new Uint8Array(await crypto.subtle.sign(ecdsa, key, payload));
      if (sig.length !== 64) return failure('unavailable');
      return json({ step, envelope: hex(payload) + hex(sig) });
    } catch {
      // Never log signed envelopes, device identities, tokens, keys or upstream error bodies.
      return failure('unavailable');
    }
  };
}
