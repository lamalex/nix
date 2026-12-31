import assert from 'node:assert/strict';
import { randomBytes, createECDH } from 'node:crypto';
import { spawn } from 'node:child_process';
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
const collection = 'org.tangled.repo.declaration';
const rkey = 'private-pilot';
const record = { $type: collection, repo: 'did:web:knot.example.org:pilot', createdAt: new Date().toISOString() };

for (const initial of [true, false]) {
  // Stand in for Bobbin's MiniDoc endpoint using the private PLC documents.
  const keys = new Map();
  const resolver = createServer((req, res) => {
    const did = new URL(req.url, directory).searchParams.get('identifier');
    if (!keys.has(did)) return res.writeHead(404).end();
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ did, signing_key: keys.get(did) }));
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
      keys.set(did, doc.verificationMethod.find(m => m.id === `${did}#atproto`).publicKeyMultibase);
    }
    console.log(`Both sessions and DID documents verified ${initial ? 'before' : 'after'} restart`);
    resolver.listen(3002, '127.0.0.1');
    await once(resolver, 'listening');
    await start('pocket', ['--db', 'pocket.sqlite', '--addr', '127.0.0.1:3001',
      '--domain', 'pocket.example.org', '--minidoc-url', 'http://127.0.0.1:3002/'], {}, `${pocket}/.well-known/did.json`);
    const alice = await login(pds, `https://${hostname}`, accounts[0], pocket);
    if (initial) {
      assert.equal(await readPocketRecord(alice, collection, rkey), null);
      await putPocketRecord(alice, collection, rkey, record);
    }
    assert.deepEqual(await readPocketRecord(alice, collection, rkey), record);
    const bob = await login(pds, `https://${hostname}`, accounts[1], pocket);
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
