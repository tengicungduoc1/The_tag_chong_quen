const headers = { 'cache-control': 'no-store' };
const errors = {
  invalid_request: 400, invalid_proof: 403, not_found: 403, unprovisioned: 403,
  report_conflict: 409, stale_generation: 409, rate_limited: 429, unavailable: 503,
};
const failure = (code) => {
  if (!Object.hasOwn(errors, code)) code = 'unavailable';
  return Response.json({ error: code }, { status: errors[code], headers });
};
const isHex = (value, length) => typeof value === 'string' && value.length === length && !/[^0-9a-f]/.test(value);
const unhex = (value) => Uint8Array.from(value.match(/../g), byte => parseInt(byte, 16));
const hex = (bytes) => Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
const noContent = () => new Response(null, { status: 204, headers });
const plain = (line) => new Response(line, { headers: { ...headers, 'content-type': 'text/plain; charset=utf-8' } });

async function readBody(message, maxBytes) {
  if (!message.body) return { error: 'invalid_request' };
  const reader = message.body.getReader();
  const bytes = new Uint8Array(maxBytes);
  let length = 0;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) {
        return { value: JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, length))) };
      }
      if (length + value.length > bytes.length) {
        // Do not await cancellation: a stream producer can keep its cancellation promise pending.
        void reader.cancel().catch(() => {});
        return { tooLarge: true };
      }
      bytes.set(value, length);
      length += value.length;
    }
  } catch {
    return { error: 'invalid_request' };
  } finally {
    reader.releaseLock();
  }
}

function validReport(report, view) {
  const event = report[20];
  const flags = report[21];
  const battery = view.getUint16(22, true);
  const lat = view.getInt32(24, true);
  const lng = view.getInt32(28, true);
  const fixAt = view.getUint32(32, true);
  const reference = view.getUint32(36, true);
  if (event > 8 || (battery !== 0 && (battery < 2500 || battery > 4500))
      || ((flags & 4) && !(flags & 2)) || ((flags & 8) && !(flags & 16))
      || (event === 0 ? reference !== 0 : reference === 0)) return false;
  if (flags & 1) {
    if (fixAt < 1704067200 || fixAt > Math.floor(Date.now() / 1000) + 300
        || Math.abs(lat) > 900000000 || Math.abs(lng) > 1800000000) return false;
  } else if (lat !== 0 || lng !== 0 || fixAt !== 0) return false;
  if (report.length === 40) return true;
  const radius = view.getUint16(40, true);
  return (flags & 1) !== 0 && [2, 5, 7].includes(event) && radius >= 1 && radius <= 150;
}

function accessPoints(report, view) {
  if ((report.length - 16) % 7 !== 0) return null;
  const seen = new Set();
  const aps = [];
  for (let offset = 16; offset < report.length; offset += 7) {
    const bytes = report.subarray(offset, offset + 6);
    const macAddress = hex(bytes).match(/../g).join(':');
    const signalStrength = view.getInt8(offset + 6);
    if ((bytes[0] & 3) || macAddress === '00:00:00:00:00:00' || seen.has(macAddress)
        || signalStrength < -127 || signalStrength > -10) return null;
    seen.add(macAddress);
    aps.push({ macAddress, signalStrength });
  }
  return aps;
}

function wifiFix(result) {
  // Ichnaea includes a fallback marker only when used. Accept only the Wi-Fi fix shape.
  if (!result || Object.keys(result).length !== 2 || !Object.hasOwn(result, 'location') || !Object.hasOwn(result, 'accuracy')) return null;
  const { location, accuracy } = result;
  if (!location || Object.keys(location).length !== 2) return null;
  const { lat, lng } = location;
  if (!Number.isFinite(lat) || Math.abs(lat) > 90 || !Number.isFinite(lng) || Math.abs(lng) > 180
      || !Number.isFinite(accuracy) || accuracy <= 0 || accuracy > 150) return null;
  return [Math.round(lat * 1e7), Math.round(lng * 1e7), Math.ceil(accuracy)];
}

export function createWifiGeolocator(url, token, request = fetch) {
  let endpoint;
  try { endpoint = new URL(url); } catch { return undefined; }
  if (endpoint.protocol !== 'https:' || endpoint.username || endpoint.password || endpoint.hash) return undefined;
  return async (wifiAccessPoints) => {
    const providerHeaders = { 'content-type': 'application/json' };
    if (token) providerHeaders.authorization = `Bearer ${token}`;
    const response = await request(endpoint, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(2500), headers: providerHeaders,
      body: JSON.stringify({ wifiAccessPoints, considerIp: false, fallbacks: { ipf: false, lacf: false } }),
    });
    if (response.status !== 200) {
      void response.body?.cancel().catch(() => {});
      return null;
    }
    // ponytail: one 2.5 s fetch/body deadline and 4 KiB response cap; revisit with a measured provider need.
    return (await readBody(response, 4096)).value;
  };
}

function uint(text, max, min = 0) {
  return typeof text === 'string' && /^(0|[1-9][0-9]*)$/.test(text)
    && text.length <= 10 && Number(text) >= min && Number(text) <= max;
}

function validReply(line) {
  if (typeof line !== 'string' || line.length > 256 || /[^\x21-\x7e]/.test(line)) return false;
  const fields = line.split('|');
  if (fields.length !== 10) return false;
  const [magic, time, revision, monitor, key, interval, schedules, action, requestId, ttl] = fields;
  if (magic !== 'CQV1' || !uint(time, 0xffff_ffff, 1) || !uint(revision, 0xffff_ffff, 1)
      || !['0', '1', '2'].includes(monitor) || !isHex(key, 32)
      || (monitor === '2' ? key === '0'.repeat(32) : key !== '0'.repeat(32)) || !uint(interval, 59, 1)) return false;
  if (schedules !== '-') {
    const entries = schedules.split(',');
    if (entries.length > 8 || !entries.every(entry => {
      const parts = entry.split(':');
      return parts.length === 2 && uint(parts[0], 127, 1) && uint(parts[1], 1439);
    })) return false;
  }
  if (action === 'N') return requestId === '0' && ttl === '0';
  return ['S', 'C'].includes(action) && uint(requestId, 0xffff_ffff, 1) && uint(ttl, 900, 1);
}

export function createVehicleHandler({ url, serviceKey, request = fetch, geolocate }) {
  const endpoint = url?.replace(/\/$/, '');
  async function rpc(name, args) {
    const response = await request(`${endpoint}/rest/v1/rpc/${name}`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(8000),
      headers: { apikey: serviceKey, authorization: `Bearer ${serviceKey}`, 'content-type': 'application/json' },
      body: JSON.stringify(args),
    });
    if (!response.ok) return { error: response.status === 429 ? 'rate_limited' : 'unavailable' };
    return response.json();
  }

  return async (req) => {
    const receivedAt = Math.floor(Date.now() / 1000);
    if (req.method !== 'POST') return Response.json({ error: 'method_not_allowed' }, { status: 405, headers: { ...headers, allow: 'POST' } });
    if (!/^application\/json(?:\s*;|\s*$)/i.test(req.headers.get('content-type') || '')) {
      return Response.json({ error: 'unsupported_media_type' }, { status: 415, headers });
    }
    // ponytail: 2048-byte request ceiling; raise only if the wire contract grows.
    const parsed = await readBody(req, 2048);
    if (parsed.tooLarge) return Response.json({ error: 'payload_too_large' }, { status: 413, headers });
    const input = parsed.value;
    if (!input || typeof input !== 'object' || Array.isArray(input) || Object.keys(input).length !== 3
        || !isHex(input.device, 64) || !isHex(input.signature, 128)) return failure('invalid_request');
    const wire = input.report;
    // All three formats are 30–72 bytes; CQW1 fits exactly 2–8 APs within this range.
    if (typeof wire !== 'string' || wire.length < 60 || wire.length > 144 || wire.length % 2
        || !isHex(wire, wire.length)) return failure('invalid_request');
    const report = unhex(wire);
    const view = new DataView(report.buffer);
    const generation = view.getUint32(4), boot = view.getUint32(8, true), seq = view.getUint32(12, true);
    if (!generation || generation > 0x7fff_ffff || !boot || !seq) return failure('invalid_request');
    const magic = wire.slice(0, 8);
    let aps;
    if (magic === '43515731') { // CQW1
      aps = accessPoints(report, view);
      if (!aps) return failure('invalid_request');
    } else if (!((magic === '43515431' && report.length === 40) || (magic === '43515432' && report.length === 42))
        || !validReport(report, view)) return failure('invalid_request');
    if (!endpoint || !serviceKey) return failure('unavailable');
    try {
      const identity = await rpc('cqv_key', { p_device: input.device, p_generation: generation });
      if (identity?.error) return failure(identity.error);
      if (!isHex(identity?.public_key, 130) || !identity.public_key.startsWith('04')) return failure('unavailable');
      const publicBytes = unhex(identity.public_key);
      if (hex(new Uint8Array(await crypto.subtle.digest('SHA-256', publicBytes))) !== input.device) return failure('unavailable');
      const key = await crypto.subtle.importKey('raw', publicBytes, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
      if (!await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, unhex(input.signature), report)) return failure('invalid_proof');
      const device = { p_device: input.device, p_public_key: identity.public_key };
      if (aps) {
        const result = await rpc('cqv_scan_allow', { ...device, p_generation: generation, p_boot: boot, p_seq: seq });
        if (result?.error) return failure(result.error);
        if (typeof result?.allowed !== 'boolean' || Object.keys(result).length !== 1) return failure('unavailable');
        if (!result.allowed || !geolocate) return noContent();
        try {
          const fix = wifiFix(await geolocate(aps));
          if (fix) return plain(['CQW1', boot, seq, ...fix, receivedAt].join('|'));
        } catch { /* Timeout/provider failure is a miss. Never log its request or URL. */ }
        return noContent();
      }
      const result = await rpc('cqv_ingest', { ...device, p_report: wire });
      if (result?.error) return failure(result.error);
      if (result?.duplicate === true && Object.keys(result).length === 1) return noContent();
      if (Object.keys(result ?? {}).length !== 1 || !validReply(result?.reply)) return failure('unavailable');
      return plain(result.reply);
    } catch {
      // Do not log identities, signatures, monitor keys, service credentials or RPC bodies.
      return failure('unavailable');
    }
  };
}
