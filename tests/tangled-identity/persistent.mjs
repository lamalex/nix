import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { randomBytes } from 'node:crypto';
import { resolveTxt } from 'node:dns/promises';
import { login, client_id, origin } from './oauth.mjs';
import { browserLogin } from './browser.mjs';
import { putPocketRecord, readPocketRecord } from '#lib/api/pocket.ts';

const initial = process.argv[2] === 'create';
const pds = 'https://id.launi.me';
const index = 'https://index.git.launi.me';
const knot = 'https://knot.git.launi.me';
const directory = 'https://plc.git.launi.me';
const account = JSON.parse(readFileSync('pilot.json'));

async function wait(url) {
  for (let i = 0; i < 60; i++) {
    if (await fetch(url).then(r => r.ok, () => false)) return;
    await sleep(500);
  }
  throw new Error(`Unavailable: ${url}`);
}

async function post(url, body, authorization) {
  const response = await fetch(url, {
    method: 'POST', headers: { 'content-type': 'application/json', ...(authorization && { authorization }) },
    body: JSON.stringify(body),
  });
  assert.ok(response.ok, `${url}: ${response.status}`);
  return response.json();
}

await wait(client_id);
assert.equal(account.handle, 'alex.launi.me');
assert.deepEqual(await resolveTxt(`_atproto.${account.handle}`), [[`did=${account.did}`]]);
const doc = await fetch(`${directory}/${account.did}`).then(r => r.json());
assert.ok(doc.alsoKnownAs.includes(`at://${account.handle}`));
assert.equal(doc.service.find(s => s.id === '#atproto_pds').serviceEndpoint, pds);
await wait(`${index}/xrpc/blue.microcosm.identity.resolveMiniDoc?identifier=${account.did}`);
// Bootstrap's profile must be indexed, or the app sends the first login to /welcome.
await wait(`${index}/xrpc/org.tangled.actor.getProfile?actor=${encodeURIComponent(`at://${account.did}/org.tangled.actor.profile/self`)}`);
if (initial) await browserLogin(account, { origin, pds, directory, bobbin: index, knot });
const { client, knotToken } = await login(pds, account, index);
const collection = 'org.tangled.repo.declaration';
const name = 'persistent';
const expected = initial ? {} : JSON.parse(readFileSync('expected.json'));
if (initial) {
  const method = 'org.tangled.repo.createRepo';
  const { did } = await post(`${knot}/xrpc/${method}`, { name, private: true, defaultBranch: 'main' },
    `Bearer ${await knotToken(method)}`);
  expected.record = { $type: collection, repo: did, createdAt: new Date().toISOString() };
  await putPocketRecord(client, collection, name, expected.record);
}
assert.deepEqual(await readPocketRecord(client, collection, name), expected.record);
const remote = `${knot}/${expected.record.repo}`;
const token = await knotToken('org.tangled.git.receivePack');
function git(...args) {
  return execFileSync('git', args, { encoding: 'utf8', env: { ...process.env,
    GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'http.extraHeader', GIT_CONFIG_VALUE_0: `Authorization: Bearer ${token}`,
  } }).trim();
}
if (initial) {
  git('init', '-q', '-b', 'main', 'work');
  writeFileSync('work/blob', randomBytes(2 * 1024 * 1024));
  git('-C', 'work', 'add', 'blob');
  git('-C', 'work', '-c', 'user.email=pilot@example.com', '-c', 'user.name=Pilot', 'commit', '-qm', 'Pilot');
  git('-C', 'work', 'push', '-q', remote, 'main');
  expected.commit = git('-C', 'work', 'rev-parse', 'HEAD');
  writeFileSync('expected.json', JSON.stringify(expected));
} else {
  git('clone', '-q', remote, 'restored');
  assert.equal(git('-C', 'restored', 'rev-parse', 'HEAD'), expected.commit);
  assert.equal((await fetch(`${remote}/info/refs?service=git-upload-pack`)).status, 401);
}
console.log(initial ? 'Created private repository and Pocket record' : 'Recovered account, Pocket record and exact Git commit after reboot');
