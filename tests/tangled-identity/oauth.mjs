import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { request } from 'node:http';
import webMetadata, { loginScopeFor } from '#lib/oauth-client-metadata.ts';
import { createAuthenticatedBobbinClient } from '#lib/api/client.ts';

// Minimal subset of Tangled web's oauth-client-metadata.json, not a browser.
const origin = 'https://git.example.org';
const client_id = `${origin}/oauth-client-metadata.json`;
const redirect_uri = `${origin}/oauth/callback`;
const pocketServiceDid = 'did:web:git.example.org';
const aud = `${pocketServiceDid}#tangled_pocket`;
const lxm = 'com.bad-example.pocket.putRecord';
const knotAudience = 'did:web:knot.example.org#tangled_knot';
const scope = [
  ...loginScopeFor({ pocket: pocketServiceDid }).split(' ')
    .filter(s => s === 'atproto' || /^rpc:com\.bad-example\.pocket\.(put|get)Record\?/.test(s)),
  ...['repo.createRepo', 'git.receivePack', 'git.uploadPack'].map(method =>
    `rpc:org.tangled.${method}?aud=${encodeURIComponent(knotAudience)}`),
].join(' ');
export const metadata = {
  ...webMetadata, client_id, client_uri: origin, redirect_uris: [redirect_uri], scope,
};
const hash = value => createHash('sha256').update(value).digest('base64url');
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');

export async function login(pds, issuer, { handle, password, did }, bobbinUrl) {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const jwk = publicKey.export({ format: 'jwk' });
  const header = encode({ typ: 'dpop+jwt', alg: 'ES256', jwk });
  let nonce;
  async function exchange(path, params, token) {
    for (let attempt = 0; attempt < 2; attempt++) {
      const htm = token ? 'GET' : 'POST';
      const payload = encode({ htm, htu: issuer + path, nonce, iat: Math.floor(Date.now() / 1000),
        jti: crypto.randomUUID(), ath: token && hash(token) });
      const input = `${header}.${payload}`;
      const signature = sign('sha256', Buffer.from(input), { key: privateKey, dsaEncoding: 'ieee-p1363' });
      const headers = { dpop: `${input}.${signature.toString('base64url')}` };
      if (token) headers.authorization = `DPoP ${token}`;
      const form = new URLSearchParams(params);
      const response = await fetch(pds + path + (token ? `?${form}` : ''), {
        method: htm, headers, body: token ? undefined : form, redirect: 'error',
      });
      nonce = response.headers.get('dpop-nonce') ?? nonce;
      const result = await response.json();
      if (result.error === 'use_dpop_nonce') continue;
      if (!response.ok) throw new Error(`${path}: ${response.status} ${result.error}`);
      return result;
    }
    throw new Error('DPoP nonce retry failed');
  }

  const code_verifier = randomBytes(32).toString('base64url');
  const state = crypto.randomUUID();
  const par = { client_id, redirect_uri, scope, state, response_type: 'code',
    code_challenge: hash(code_verifier), code_challenge_method: 'S256' };
  await assert.rejects(exchange('/oauth/par', { ...par, redirect_uri: `${origin}/other` }), /400 invalid_request/);
  await assert.rejects(exchange('/oauth/par', { ...par, client_id: `${origin}/other.json` }), /invalid_client/);
  const { request_uri } = await exchange('/oauth/par', par);
  assert.ok(request_uri);
  const authorize = `/oauth/authorize?${new URLSearchParams({ client_id, request_uri })}`;
  const cookies = new Map();
  // Exercise the provider's HTTP forms with an isolated per-user cookie jar.
  async function page(path, body) {
    const headers = body ? {
      'content-type': 'application/json', 'sec-fetch-mode': 'same-origin', 'sec-fetch-site': 'same-origin',
      origin: issuer, referer: issuer + authorize, 'x-csrf-token': cookies.get('csrf-token'),
      cookie: Array.from(cookies, pair => pair.join('=')).join('; '),
    } : { 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', 'sec-fetch-site': 'cross-site' };
    const response = await new Promise((resolve, reject) => {
      request(pds + path, { method: body ? 'POST' : 'GET', headers }, resolve)
        .on('error', reject).end(JSON.stringify(body));
    });
    for (const value of response.headers['set-cookie'] ?? []) {
      const [name, content] = value.split(';')[0].split('=');
      cookies.set(name, content);
    }
    let text = '';
    for await (const chunk of response) text += chunk;
    assert.equal(response.statusCode, 200, `${path.split('?')[0]} returned ${response.statusCode}`);
    if (body) return JSON.parse(text);
  }
  await page(authorize);
  const api = '/@atproto/oauth-provider/~api';
  const signed = await page(`${api}/sign-in`, { identifier: handle, password, locale: 'en', remember: true });
  assert.equal(signed.account.did, did);
  const consent = await page(`${api}/consent`, { did, scope });
  const next = new URL(consent.url);
  assert.equal(next.origin, issuer);
  assert.equal(next.pathname, '/oauth/authorize/redirect');
  const redirect = await new Promise((resolve, reject) => {
    request(pds + next.pathname + next.search, { headers: {
      origin: issuer, referer: issuer + authorize, 'sec-fetch-mode': 'navigate',
      'sec-fetch-dest': 'document', 'sec-fetch-site': 'same-origin',
    } }, resolve).on('error', reject).end();
  });
  redirect.resume();
  assert.ok([302, 303].includes(redirect.statusCode));
  const location = new URL(redirect.headers.location);
  assert.equal(location.origin + location.pathname, redirect_uri);
  const callback = location.searchParams;
  assert.equal(callback.get('state'), state);
  assert.equal(callback.get('iss'), issuer);
  assert.ok(callback.has('code'));
  const tokens = await exchange('/oauth/token', { client_id, redirect_uri, code_verifier,
    grant_type: 'authorization_code', code: callback.get('code') });
  assert.equal(tokens.sub, did);
  assert.ok(tokens.refresh_token);
  const refreshed = await exchange('/oauth/token', { client_id, grant_type: 'refresh_token', refresh_token: tokens.refresh_token });
  assert.equal(refreshed.sub, did);
  const service = '/xrpc/com.atproto.server.getServiceAuth';
  const { token } = await exchange(service, { aud, lxm }, refreshed.access_token);
  const claims = JSON.parse(Buffer.from(token.split('.')[1], 'base64url'));
  assert.equal(claims.iss, did);
  assert.equal(claims.lxm, lxm);
  assert.equal(claims.aud, aud);
  await assert.rejects(exchange(service, { aud: 'did:web:other.example.org#tangled_pocket', lxm }, refreshed.access_token), /401|403/);
  await assert.rejects(exchange(service, { aud, lxm: 'com.bad-example.pocket.deleteRecord' }, refreshed.access_token), /401|403/);
  console.log('OAuth consent, redirect, code exchange, refresh and Pocket audience/method isolation passed');
  // Only service-token requests may reach the PDS. Never proxy the record body.
  const client = createAuthenticatedBobbinClient({ bobbinUrl, pocketServiceDid }, {
    session: { token: refreshed },
    async handle(path, init) {
      const url = new URL(path, issuer);
      assert.equal(url.origin + url.pathname, issuer + service);
      assert.ok(!init?.body);
      return Response.json(await exchange(service, url.searchParams, refreshed.access_token));
    },
  });
  return {
    client,
    async knotToken(lxm) {
      const { token } = await exchange(service, { aud: knotAudience, lxm }, refreshed.access_token);
      return token;
    },
  };
}
