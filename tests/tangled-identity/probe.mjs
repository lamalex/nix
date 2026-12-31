import assert from 'node:assert/strict';
import { randomBytes, createECDH } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { setTimeout as sleep } from 'node:timers/promises';
import { metadata, login } from './oauth.mjs';
import { putPocketRecord, readPocketRecord } from '#lib/api/pocket.ts';
import { mainSchema as getRecord } from '#lib/api/lexicons/types/com/bad-example/pocket/getRecord.ts';

const directory = 'http://127.0.0.1:2582';
const pds = 'http://127.0.0.1:3000';
const hostname = 'identity.example.com';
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
const bobbin = 'http://127.0.0.1:8090';
const knot = 'http://127.0.0.1:5555';
const masterKey = randomBytes(32).toString('base64');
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

for (const initial of [true, false]) {
  // Slingshot fixture behind Bobbin, populated from the private PLC documents.
  const docs = new Map();
  const resolver = createServer((req, res) => {
    const url = new URL(req.url, directory);
    const did = url.searchParams.get('identifier');
    if (url.pathname !== '/xrpc/blue.microcosm.identity.resolveMiniDoc' || !docs.has(did)) {
      return res.writeHead(404).end();
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify(docs.get(did)));
  });
  const children = [];
  async function start(exe, args, env, health) {
    const child = spawn(exe, args, { env: { ...process.env, ...env }, stdio: 'inherit' });
    children.push(child);
    for (let i = 0; i < 100 && child.exitCode === null; i++) {
      if (await fetch(health).then(r => r.ok, () => false)) return;
      await sleep(100);
    }
    throw new Error(`${exe} failed to start`);
  }
  try {
    await start(process.execPath, [process.argv[2]], {
      DATABASE_URL: 'postgres://plc@127.0.0.1/plc', PORT: '2582',
    }, `${directory}/_health`);
    await start(process.execPath, ['server/index.ts'], {
      ...settings, PILOT_CLIENT_ID: metadata.client_id, PILOT_METADATA: JSON.stringify(metadata),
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
    for (const { handle, password, did } of accounts) {
      const session = await rpc('createSession', { identifier: handle, password });
      assert.equal(session.did, did);
      const doc = await fetch(`${directory}/${did}`).then(r => r.json());
      assert.equal(doc.id, did);
      assert.ok(doc.alsoKnownAs.includes(`at://${handle}`));
      assert.equal(doc.service.find(s => s.id === '#atproto_pds').serviceEndpoint, `https://${hostname}`);
      docs.set(did, { did, handle, pds: `https://${hostname}`,
        signing_key: doc.verificationMethod.find(m => m.id === `${did}#atproto`).publicKeyMultibase });
    }
    console.log(`Both sessions and DID documents verified ${initial ? 'before' : 'after'} restart`);
    resolver.listen(3002, '127.0.0.1');
    await once(resolver, 'listening');
    await start('bobbin', [], {
      BOBBIN_BIND: '127.0.0.1:8090', BOBBIN_SERVICE_DID: 'did:web:index.git.example.org',
      BOBBIN_SLINGSHOT_URL: 'http://127.0.0.1:3002', BOBBIN_POCKET_URL: pocket,
      BOBBIN_POCKET_SERVICE_DID: 'did:web:git.example.org', BOBBIN_VIEWER_ORIGINS: metadata.client_uri,
      BOBBIN_LOG: 'error',
    }, `${bobbin}/xrpc/org.tangled.bobbin.getCoverage`);
    await start('pocket', ['--db', 'pocket.sqlite', '--addr', '127.0.0.1:3001',
      '--domain', 'pocket.example.org', '--minidoc-url', `${bobbin}/xrpc/blue.microcosm.identity.resolveMiniDoc`],
      {}, `${pocket}/.well-known/did.json`);
    await start('knot-server', [], {
      KNOT_HOSTNAME: 'knot.example.org', KNOT_ADMINS: accounts[0].did, KNOT_CONTACT_EMAIL: 'admin@example.org',
      KNOT_LISTEN_ADDR: '127.0.0.1:5555', KNOT_SSH_LISTEN_ADDR: '127.0.0.1:2222',
      KNOT_INTERNAL_LISTEN_ADDR: '127.0.0.1:5444', KNOT_TLS_HTTP3: 'false',
      KNOT_SCAN_PATH: `${process.cwd()}/repositories`, KNOT_LFS_STORE_PATH: `${process.cwd()}/lfs`,
      KNOT_SSH_HOST_KEY_FILE: `${process.cwd()}/keys/host`, KNOT_SEALED_KEY_FILE: `${process.cwd()}/keys/sealed`,
      KNOT_MASTER_KEY_ENV: 'KNOT_MASTER_KEY', KNOT_MASTER_KEY: masterKey,
      KNOT_APPVIEW_ENDPOINT: metadata.client_uri, KNOT_GIT_OBJECT_FORMAT: 'sha1',
      KNOT_CRAWLERS: '', KNOT_SYNC_INDEXERS: '[]', KNOT_ADMISSION: 'closed',
      KNOT_SOCIAL_FOSTER_URL: '',
      // Only for the loopback-only build sandbox: the PLC has no external address or TLS.
      KNOT_PLC_DIRECTORY: directory, KNOT_HTTP_REQUIRE_HTTPS: 'false', KNOT_HTTP_BLOCK_PRIVATE_ADDRESSES: 'false',
    }, `${knot}/xrpc/_health`);
    const { client: alice, knotToken } = await login(pds, `https://${hostname}`, accounts[0], bobbin);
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
    git(['clone', '-q', remote, dest], await knotToken('org.tangled.git.uploadPack'));
    assert.equal(git(['-C', dest, 'rev-parse', 'HEAD']), commit);
    const { client: bob, knotToken: bobToken } = await login(pds, `https://${hostname}`, accounts[1], bobbin);
    const refs = `${remote}/info/refs?service=git-upload-pack`;
    assert.equal((await fetch(refs)).status, 401);
    const stranger = await fetch(refs, { headers: { authorization: `Bearer ${await bobToken('org.tangled.git.uploadPack')}` } });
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
    resolver.close();
    for (const child of children.reverse()) {
      if (child.exitCode !== null || child.signalCode) continue;
      const exited = once(child, 'exit');
      child.kill();
      await exited;
    }
  }
}
