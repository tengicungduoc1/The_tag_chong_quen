import assert from 'node:assert/strict';
import { test } from 'node:test';

const module = await import('../functions/cq-ownership/ownership.mjs').catch(error => {
  if (error.code !== 'ERR_MODULE_NOT_FOUND') throw error;
  return {};
});
const algorithm = { name: 'ECDSA', namedCurve: 'P-256' };
const signing = { name: 'ECDSA', hash: 'SHA-256' };
const url = 'https://supabase.invalid';
const owner = 'a0000000-0000-4000-8000-000000000001';
const tagId = 'b0000000-0000-4000-8000-000000000001';
const hex = value => Buffer.from(value).toString('hex');
const token = changes => 'e30.' + Buffer.from(JSON.stringify({
  iss: `${url}/auth/v1`, sub: owner, role: 'authenticated', amr: [{ method: 'oauth' }], ...changes,
})).toString('base64url') + '.trusted-by-auth-fixture';
const response = (value, status = 200) => Response.json(value, { status });

async function setup(overrides = {}) {
  assert.equal(typeof module.createOwnershipHandler, 'function', 'ownership Edge handler must exist');
  const server = await crypto.subtle.generateKey(algorithm, true, ['sign', 'verify']);
  const board = await crypto.subtle.generateKey(algorithm, true, ['sign', 'verify']);
  const publicKey = new Uint8Array(await crypto.subtle.exportKey('raw', board.publicKey));
  const device = hex(await crypto.subtle.digest('SHA-256', publicKey));
  const config = {
    url, anonKey: 'anon-fixture', serviceKey: 'service-fixture',
    signingKey: Buffer.from(await crypto.subtle.exportKey('pkcs8', server.privateKey)).toString('base64'),
  };
  const calls = [];
  let capsule;
  let phase = 'challenge';
  const fetch = async (address, options) => {
    const path = new URL(address).pathname;
    const authorization = new Headers(options.headers).get('authorization');
    calls.push(path);
    if (path === '/auth/v1/user') {
      assert.equal(new Headers(options.headers).get('apikey'), 'anon-fixture');
      return overrides.auth?.(authorization) ?? response({
        id: owner, role: 'authenticated', app_metadata: { provider: 'google', providers: ['google'] },
        identities: [{ provider: 'google' }],
      });
    }
    assert.equal(authorization, 'Bearer service-fixture');
    const args = JSON.parse(options.body);
    if (args.p_op === 'remove') {
      assert.ok(path.endsWith('/cq_claim'));
      assert.deepEqual(args, { p_op: 'remove', p_owner: owner, p_tag_id: tagId });
      return response({ step: 'removed' });
    }
    assert.equal(args.p_device, device);
    if (path.endsWith('/cq_claim_key')) {
      return response(overrides.publicKey ?? hex(publicKey));
    }
    assert.ok(path.endsWith('/cq_claim'));
    assert.equal(args.p_owner, owner);
    assert.equal(args.p_generation, 17);
    if (overrides.rpcError) return response({ error: overrides.rpcError });
    if (args.p_op === 'begin') {
      assert.match(args.p_entropy, /^[0-9a-f]{128}$/);
      capsule ??= device + '00000011' + args.p_entropy;
    } else {
      assert.equal(args.p_body, capsule);
      phase = { proof: 'ticket', finish: 'commit', ack: 'linked' }[args.p_op];
    }
    return response(phase === 'linked' ? { step: phase } : { step: phase, body: capsule });
  };
  const handler = module.createOwnershipHandler({ ...config, ...overrides.config, request: fetch });
  const send = (body, bearer = token()) => handler(new Request(`${url}/functions/v1/cq-ownership`, {
    method: 'POST', headers: bearer ? { authorization: `Bearer ${bearer}` } : {}, body: JSON.stringify(body),
  }));
  const fromBoard = async (kind, envelope) => {
    const payload = Buffer.from(envelope, 'hex').subarray(0, 101);
    payload[0] = kind;
    const signature = await crypto.subtle.sign(signing, board.privateKey, payload);
    return hex(payload) + hex(signature);
  };
  const verify = async (result, step, kind, initial) => {
    assert.equal(result.status, 200);
    const body = await result.json();
    assert.equal(body.step, step);
    assert.match(body.envelope, /^[0-9a-f]{330}$/);
    const raw = Buffer.from(body.envelope, 'hex');
    assert.equal(raw[0], kind);
    assert.equal(hex(raw.subarray(1, 33)), device);
    assert.equal(raw.readUInt32BE(33), 17);
    if (initial) assert.equal(body.envelope.slice(2, 202), initial.slice(2, 202));
    assert.equal(await crypto.subtle.verify(signing, server.publicKey, raw.subarray(101), raw.subarray(0, 101)), true);
    return body.envelope;
  };
  return { board, send, fromBoard, verify, device, calls };
}

test('P-256 envelopes preserve exact bytes through durable activation and resume', async () => {
  const { send, fromBoard, verify, device, calls } = await setup();
  const begin = { op: 'begin', device, generation: 17 };
  const challenge = await verify(await send(begin), 'challenge', 1);
  const proof = await fromBoard(2, challenge);
  const ticket = await verify(await send({ op: 'proof', envelope: proof }), 'ticket', 3, challenge);
  await verify(await send(begin), 'ticket', 3, challenge);
  const commit = await verify(await send({ op: 'finish', envelope: await fromBoard(4, ticket) }), 'commit', 5, challenge);
  await verify(await send(begin), 'commit', 5, challenge);
  const ack = await send({ op: 'ack', envelope: await fromBoard(6, commit) });
  assert.equal(ack.status, 200);
  assert.deepEqual(await ack.json(), { step: 'linked' });
  assert.equal(calls.filter(path => path === '/auth/v1/user').length, 6);
  assert.deepEqual(await (await send({ op: 'remove', tag_id: tagId })).json(), { step: 'removed' });
});

test('wrong kind, malformed encoding, and tampered signatures never reach claim mutation', async () => {
  const { send, fromBoard, verify, device, calls } = await setup();
  const challenge = await verify(await send({ op: 'begin', device, generation: 17 }), 'challenge', 1);
  const proof = await fromBoard(2, challenge);
  for (const [body, status] of [
    [{ op: 'finish', envelope: proof }, 400],
    [{ op: 'proof', envelope: proof.toUpperCase() }, 400],
    [{ op: 'proof', envelope: proof.slice(0, -2) }, 400],
    [{ op: 'proof', envelope: proof.slice(0, 74) + (proof[74] === '0' ? '1' : '0') + proof.slice(75) }, 403],
    [{ op: 'begin', device, generation: 0 }, 400],
    [{ op: 'begin', device, generation: 2 ** 31 }, 400],
  ]) assert.equal((await send(body)).status, status);
  assert.equal(calls.filter(path => path.endsWith('/cq_claim')).length, 1);
});

test('resume and remove require Auth and a verified Google OAuth account', async () => {
  const denied = await setup({ auth: () => response({}, 401) });
  const begin = { op: 'begin', device: denied.device, generation: 17 };
  assert.equal((await denied.send(begin, '')).status, 401);
  assert.equal((await denied.send(begin)).status, 401);
  assert.deepEqual(denied.calls, ['/auth/v1/user']);
  const android = await setup({ config: { authIssuer: 'https://auth.invalid/auth/v1' } });
  const oidc = token({ iss: 'https://auth.invalid/auth/v1', amr: [{ method: 'oidc' }] });
  assert.equal((await android.send({ op: 'remove', tag_id: tagId }, oidc)).status, 200);
  const valid = await setup();
  assert.equal((await valid.send({ op: 'remove', tag_id: tagId }, token({ iss: 'https://wrong.invalid/auth/v1' }))).status, 401);
  assert.equal((await valid.send({ op: 'remove', tag_id: tagId }, token({ amr: [{ method: 'password' }] }))).status, 403);
  assert.equal((await valid.send({ op: 'remove', tag_id: tagId }, token({ sub: tagId }))).status, 401);
  assert.ok(valid.calls.every(path => path === '/auth/v1/user'));
  const password = await setup({ auth: () => response({
    id: owner, role: 'authenticated', app_metadata: { provider: 'email', providers: ['email'] }, identities: [],
  }) });
  assert.equal((await password.send({ op: 'remove', tag_id: tagId })).status, 403);
});

test('unprovisioned or misconfigured deployments fail closed', async () => {
  const off = await setup({ config: { signingKey: '' } });
  assert.equal((await off.send({ op: 'begin', device: off.device, generation: 17 })).status, 503);
  assert.ok(!off.calls.some(path => path.includes('/rpc/')));
  for (const [rpcError, status] of [['unprovisioned', 403], ['claim_conflict', 409], ['rate_limited', 429]]) {
    const edge = await setup({ rpcError });
    const result = await edge.send({ op: 'begin', device: edge.device, generation: 17 });
    assert.equal(result.status, status);
    assert.deepEqual(await result.json(), { error: rpcError });
  }
});
