import assert from 'node:assert/strict';
import { randomBytes, createECDH } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { once } from 'node:events';
import { createRequire } from 'node:module';
import { setTimeout as sleep } from 'node:timers/promises';
import { client_id, origin, login } from './oauth.mjs';
import { resolve4 } from 'node:dns/promises';
import { toBase58Btc } from '@atcute/multibase';
import { putPocketRecord, readPocketRecord } from '#lib/api/pocket.ts';
import { mainSchema as getRecord } from '#lib/api/lexicons/types/com/bad-example/pocket/getRecord.ts';

const directory = 'https://plc.example.com';
const hostname = 'identity.example.com';
const pds = `https://${hostname}`;
const secret = () => randomBytes(32).toString('hex');
const rotation = createECDH('secp256k1');
rotation.generateKeys();
const settings = {
  PDS_HOSTNAME: hostname,
  PDS_PORT: '3000',
  PDS_DATA_DIRECTORY: `${process.cwd()}/data`,
  PDS_BLOBSTORE_DISK_LOCATION: `${process.cwd()}/blocks`,
  PDS_DID_PLC_URL: directory,
  PDS_JWT_SECRET: secret(),
  PDS_ADMIN_PASSWORD: secret(),
  PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX: rotation.getPrivateKey('hex'),
  PDS_INVITE_REQUIRED: 'true',
  LOG_ENABLED: 'false',
};

async function rpc(method, body, authorization) {
  const response = await fetch(`${pds}/xrpc/com.atproto.server.${method}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(authorization && { authorization }) },
    body: JSON.stringify(body),
  });
  const result = await response.json();
  if (!response.ok) throw new Error(`${method}: ${response.status} ${result.error}`);
  return result;
}

const accounts = ['alice', 'bob'].map(name => ({
  handle: `${name}.${hostname}`, email: `${name}@example.com`, password: secret(),
}));
const pocket = 'http://127.0.0.1:3001';
const hydrant = 'http://127.0.0.1:3002';
const bobbin = 'https://index.git.example.org';
const knot = 'https://knot.example.org';
const masterKey = randomBytes(32).toString('base64');
// Bobbin signs viewer sessions with a multicodec secp256k1 private key.
const viewerKey = `z${toBase58Btc(Buffer.concat([Buffer.from([0x81, 0x26]), randomBytes(32)]))}`;
const collection = 'org.tangled.repo.declaration';
const rkey = 'private-pilot';
let record, commit;

function git(args, token) {
  const env = { ...process.env, GIT_TERMINAL_PROMPT: '0' };
  if (token) {
    env.GIT_CONFIG_COUNT = '1';
    env.GIT_CONFIG_KEY_0 = 'http.extraHeader';
    env.GIT_CONFIG_VALUE_0 = `Authorization: Bearer ${token}`;
  }
  return execFileSync('git', args, { env, encoding: 'utf8', timeout: 30000 }).trim();
}

for (const url of [origin, directory, pds, bobbin, knot]) {
  assert.deepEqual(await resolve4(new URL(url).hostname), ['127.0.0.1']);
}
await assert.rejects(resolve4('unlisted.git.example.org'));

for (const initial of [true, false]) {
  const children = [];
  async function start(exe, args, env, health) {
    const child = spawn(exe, args, { env: { ...process.env, ...env }, stdio: 'inherit' });
    children.push(child);
    for (let i = 0; i < 100 && child.exitCode === null; i++) {
      if (await fetch(health).then(r => r.ok, () => false)) return;
      await sleep(100);
    }
    throw new Error(`${exe} failed to start: ${health}`, { cause: await fetch(health).then(r => r.status, e => e) });
  }
  try {
    await start(process.execPath, [process.argv[2]], {
      DATABASE_URL: 'postgres://plc@127.0.0.1/plc', PORT: '2582',
    }, `${directory}/_health`);
    await start(process.execPath, ['server/index.ts'], {
      ...settings, PILOT_CLIENT_ID: client_id,
    }, `${pds}/xrpc/_health`);
    if (initial) {
      await assert.rejects(rpc('createAccount', accounts[0]), /Invite/);
      const admin = 'Basic ' + Buffer.from(`admin:${settings.PDS_ADMIN_PASSWORD}`).toString('base64');
      for (const account of accounts) {
        const { code } = await rpc('createInviteCode', { useCount: 1 }, admin);
        const { did } = await rpc('createAccount', { ...account, inviteCode: code });
        assert.match(did, /^did:plc:/);
        account.did = did;
      }
      assert.notEqual(accounts[0].did, accounts[1].did);
      console.log('Invite enforcement and two independent PLC registrations passed');
    }
    await start('knot-server', [], {
      KNOT_HOSTNAME: 'knot.example.org', KNOT_ADMINS: accounts[0].did, KNOT_CONTACT_EMAIL: 'admin@example.org',
      KNOT_LISTEN_ADDR: '127.0.0.1:5555', KNOT_SSH_LISTEN_ADDR: '127.0.0.1:2222',
      KNOT_INTERNAL_LISTEN_ADDR: '127.0.0.1:5444', KNOT_TLS_HTTP3: 'false',
      KNOT_SCAN_PATH: `${process.cwd()}/repositories`, KNOT_LFS_STORE_PATH: `${process.cwd()}/lfs`,
      KNOT_SSH_HOST_KEY_FILE: `${process.cwd()}/keys/host`, KNOT_SEALED_KEY_FILE: `${process.cwd()}/keys/sealed`,
      KNOT_MASTER_KEY_ENV: 'KNOT_MASTER_KEY', KNOT_MASTER_KEY: masterKey,
      KNOT_APPVIEW_ENDPOINT: origin, KNOT_GIT_OBJECT_FORMAT: 'sha1',
      KNOT_CRAWLERS: '', KNOT_SYNC_INDEXERS: '[]', KNOT_ADMISSION: 'closed',
      KNOT_SOCIAL_FOSTER_URL: '',
      KNOT_PLC_DIRECTORY: directory, KNOT_HTTP_BLOCK_PRIVATE_ADDRESSES: 'false',
    }, `${knot}/xrpc/_health`);
    await start('hydrant', [], {
      HYDRANT_API_BIND: '127.0.0.1:3002', HYDRANT_DATABASE_PATH: `${process.cwd()}/hydrant.db`,
      // Index shared account records only. Knot's private repositories aren't on this feed.
      HYDRANT_PLC_URL: directory, HYDRANT_RELAY_HOSTS: `pds::${pds}`,
      HYDRANT_CRAWLER_URLS: `list_repos::${pds}`,
      HYDRANT_ALLOW_PRIVATE_NETWORKS: 'true', HYDRANT_VERIFY_SIGNATURES: 'full',
      HYDRANT_FILTER_COLLECTIONS: 'org.tangled.*', HYDRANT_API_TCP_MANAGEMENT: 'true', RUST_LOG: 'warn',
    }, `${hydrant}/health`);
    await start('bobbin', [], {
      BOBBIN_BIND: '127.0.0.1:8090', BOBBIN_SERVICE_DID: 'did:web:index.git.example.org',
      BOBBIN_PRIVATE_SYNC_PRIVATE_KEY: viewerKey, BOBBIN_PRIVATE_SYNC_SERVICE_ENDPOINT: bobbin,
      BOBBIN_SLINGSHOT_URL: hydrant, BOBBIN_HYDRANT_URL: hydrant, BOBBIN_POCKET_URL: pocket,
      BOBBIN_POCKET_SERVICE_DID: 'did:web:git.example.org', BOBBIN_VIEWER_ORIGINS: origin, BOBBIN_CORS_ORIGINS: origin,
      BOBBIN_LOG: 'warn',
    }, `${bobbin}/xrpc/org.tangled.bobbin.getCoverage`);
    // Hydrant staggers subscriptions and starts at the live tail on first boot.
    // Its HTTP health endpoint can answer before it is listening to the PDS.
    const feed = `${hydrant}/firehose/sources`;
    for (let i = 0; ; i++) {
      const sources = await fetch(feed).then(r => r.json());
      if (sources.length === 1 && sources[0].url === `${pds}/` && sources[0].stats?.last_connected_at) break;
      assert.ok(i < 100, `PDS feed did not connect: ${JSON.stringify(sources)}`);
      await sleep(100);
    }
    for (const { handle, password, did } of accounts) {
      const session = await rpc('createSession', { identifier: handle, password });
      assert.equal(session.did, did);
      const doc = await fetch(`${directory}/${did}`).then(r => r.json());
      assert.equal(doc.id, did);
      assert.ok(doc.alsoKnownAs.includes(`at://${handle}`));
      assert.equal(doc.service.find(s => s.id === '#atproto_pds').serviceEndpoint, pds);
      const mini = await fetch(`${bobbin}/xrpc/blue.microcosm.identity.resolveMiniDoc?identifier=${did}`).then(r => r.json());
      assert.equal(mini.did, did, JSON.stringify(mini));
      assert.equal(mini.handle, handle);
      assert.equal(new URL(mini.pds).origin, pds);
      assert.equal(mini.signing_key, doc.verificationMethod.find(m => m.id === `${did}#atproto`).publicKeyMultibase);
      if (did === accounts[0].did) {
        // Only this synthetic profile belongs on the shared feed. The declaration stays in Pocket.
        const profile = { $type: 'org.tangled.actor.profile', description: initial ? 'Pilot' : 'Updated pilot' };
        const write = await fetch(`${pds}/xrpc/com.atproto.repo.putRecord`, {
          method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${session.accessJwt}` },
          body: JSON.stringify({ repo: did, collection: profile.$type, rkey: 'self', record: profile }),
        });
        assert.equal(write.status, 200);
        const { uri, cid } = await write.json();
        const query = new URLSearchParams({ uri, cid });
        const settled = await fetch(`${bobbin}/xrpc/org.tangled.bobbin.awaitRecord?${query}`).then(r => r.json());
        assert.equal(settled.status, 'indexed', JSON.stringify(settled));
        assert.equal(settled.cid, cid);
        const indexed = await fetch(`${bobbin}/xrpc/org.tangled.actor.getProfile?actor=${uri}`).then(r => r.json());
        assert.equal(indexed.value.description, profile.description);
        console.log(`Bobbin indexed the signed profile ${initial ? 'creation' : 'update'} via Hydrant`);
      }
    }
    console.log(`Both sessions and Slingshot MiniDocs verified ${initial ? 'before' : 'after'} restart`);
    await start('pocket', ['--db', 'pocket.sqlite', '--addr', '127.0.0.1:3001',
      '--domain', 'pocket.example.org', '--minidoc-url', `${bobbin}/xrpc/blue.microcosm.identity.resolveMiniDoc`],
      {}, `${pocket}/.well-known/did.json`);
    await start('bun', [`${process.env.WEB_ROOT}/build/index.js`], {
      HOST: '127.0.0.1', PORT: '18464', ORIGIN: origin, NODE_ENV: 'production', BOBBIN_URL: bobbin,
      PRIMARY_KNOT: new URL(knot).hostname, PRIMARY_SPINDLE: 'mill.git.example.org',
      BLOB_URL: origin, AVATAR_URL: origin, CAMO_URL: origin, OGRE_URL: origin, ACTIVITY_URL: origin,
      POCKET_SERVICE_DID: 'did:web:git.example.org', DELIBERI_URL: 'https://notify.git.example.org',
      MIGRATOR_URL: 'https://import.git.example.org', TANGLED_SITES_URL: 'https://sites.git.example.org',
      HYDRANT_SUBSCRIBE_URL: 'ws://127.0.0.1:3002/subscribe', LOOKUP_CACHE_TTL_MS: '0',
    }, client_id);
    const metadata = await fetch(client_id).then(r => r.json());
    assert.equal(metadata.client_id, client_id);
    assert.deepEqual(metadata.redirect_uris, [`${origin}/oauth/callback`]);
    const webDid = await fetch(`${origin}/.well-known/did.json`).then(r => r.json());
    assert.equal(webDid.id, 'did:web:git.example.org');
    assert.equal(webDid.service.find(s => s.id === '#tangled_pocket').serviceEndpoint, bobbin);
    const page = await fetch(`${origin}/oauth/callback`);
    assert.equal(page.status, 200);
    assert.match(await page.text(), /_app\/immutable/);
    console.log('Private DNS, HTTPS, Tangled web callback and Pocket discovery verified');
    if (initial) {
      const { chromium } = createRequire(`${process.env.WEB_ROOT}/package.json`)('playwright');
      const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
      try {
        const tab = await browser.newPage();
        tab.setDefaultTimeout(15000);
        const unexpected = new Set();
        tab.on('request', req => {
          const url = new URL(req.url());
          if (![origin, pds, directory, bobbin, knot].includes(url.origin)) unexpected.add(url.origin);
        });
        const errors = [];
        let timelineLoaded = false;
        tab.on('pageerror', err => errors.push(err.name));
        tab.on('response', res => {
          if (res.ok() && res.url().split('?')[0] === `${bobbin}/xrpc/org.tangled.feed.getTimeline`) timelineLoaded = true;
          if (res.status() >= 500) errors.push(`${res.status()} ${new URL(res.url()).pathname}`);
        });
        await tab.goto(`${origin}/login`, { waitUntil: 'networkidle' });
        const handle = tab.getByLabel('Handle', { exact: true });
        await handle.fill(accounts[0].handle);
        await handle.press('Enter');
        const password = tab.locator('input[type=password]');
        await password.waitFor();
        assert.equal(new URL(tab.url()).origin, pds);
        await password.fill(accounts[0].password);
        await tab.getByRole('button', { name: 'Sign in', exact: true }).click();
        await tab.getByRole('button', { name: 'Authorize', exact: true }).click();
        await tab.waitForURL(url => url.origin === origin && !url.pathname.startsWith('/oauth'));
        await tab.waitForFunction(did => localStorage.getItem('tangled.currentDid') === did &&
          localStorage.getItem(`atcute-oauth:sessions:${did}`) !== null, accounts[0].did);
        await tab.waitForLoadState('networkidle');
        assert.deepEqual([...unexpected], []);
        assert.deepEqual(errors, []);
        assert.ok(timelineLoaded, 'Expected a successful timeline response from Bobbin');
        const cookies = await tab.context().cookies(bobbin);
        assert.ok(cookies.some(c => c.name === '__Host-tangled.api.viewer' && c.secure && c.httpOnly));
        console.log('Chromium verified private Tangled login, account session and Bobbin viewer cookie');
      } finally {
        await browser.close();
      }
    }
    const { client: alice, knotToken } = await login(pds, accounts[0], bobbin);
    if (initial) {
      assert.equal(await readPocketRecord(alice, collection, rkey), null);
      const method = 'org.tangled.repo.createRepo';
      const response = await fetch(`${knot}/xrpc/${method}`, {
        method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${await knotToken(method)}` },
        body: JSON.stringify({ name: rkey, private: true, defaultBranch: 'main' }),
      });
      const result = await response.json();
      assert.equal(response.status, 200, `${result.error}: ${result.message}`);
      assert.match(result.did, /^did:plc:/);
      record = { $type: collection, repo: result.did, createdAt: new Date().toISOString() };
      await putPocketRecord(alice, collection, rkey, record);
      git(['init', '-q', '--initial-branch=main', '--object-format=sha1', 'work']);
      writeFileSync('work/README.md', 'Private pilot\n');
      git(['-C', 'work', 'add', 'README.md']);
      git(['-C', 'work', '-c', 'user.name=Alice', '-c', 'user.email=alice@example.com', 'commit', '-qm', 'Pilot']);
      commit = git(['-C', 'work', 'rev-parse', 'HEAD']);
      git(['-C', 'work', 'push', '-q', `${knot}/${record.repo}`, 'main'], await knotToken('org.tangled.git.receivePack'));
    }
    assert.deepEqual(await readPocketRecord(alice, collection, rkey), record);
    const doc = await fetch(`${directory}/${record.repo}`).then(r => r.json());
    assert.equal(doc.id, record.repo);
    const remote = `${knot}/${record.repo}`;
    const dest = initial ? 'clone' : 'restored';
    // Tangled web requests receivePack, which Knot also accepts for reads.
    git(['clone', '-q', remote, dest], await knotToken('org.tangled.git.receivePack'));
    assert.equal(git(['-C', dest, 'rev-parse', 'HEAD']), commit);
    const { client: bob, knotToken: bobToken } = await login(pds, accounts[1], bobbin);
    const refs = `${remote}/info/refs?service=git-upload-pack`;
    assert.equal((await fetch(refs)).status, 401);
    const stranger = await fetch(refs, { headers: { authorization: `Bearer ${await bobToken('org.tangled.git.receivePack')}` } });
    assert.equal(stranger.status, 404);
    console.log('Knot clone matched pushed SHA-1; anonymous and nonmember Git reads denied');
    assert.equal(await readPocketRecord(bob, collection, rkey), null);
    const denied = await bob.xrpc.call(getRecord, { params: { collection, rkey, repo: accounts[0].did } });
    assert.equal(denied.ok, false);
    assert.equal(denied.data.error, 'Forbidden');
    const query = new URLSearchParams({ repo: accounts[0].did, collection, rkey });
    const publicRecord = await fetch(`${pds}/xrpc/com.atproto.repo.getRecord?${query}`);
    assert.equal((await publicRecord.json()).error, 'RecordNotFound');
    console.log(`Private declaration verified in Pocket only; cross-account read denied ${initial ? 'before' : 'after'} restart`);
  } finally {
    for (const child of children.reverse()) {
      if (child.exitCode !== null || child.signalCode) continue;
      const exited = once(child, 'exit');
      child.kill();
      await exited;
    }
  }
}
