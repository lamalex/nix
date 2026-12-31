import { randomBytes } from 'node:crypto';
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';

const pds = 'https://id.launi.me';
for (const url of [`${pds}/xrpc/_health`, 'https://plc.git.launi.me/_health']) {
  for (let i = 0; ; i++) {
    if (await fetch(url).then(r => r.ok, () => false)) break;
    if (i >= 60) throw new Error(`Unavailable: ${url}`);
    await sleep(500);
  }
}

async function rpc(method, body, authorization) {
  const response = await fetch(`${pds}/xrpc/com.atproto.server.${method}`, {
    method: 'POST', redirect: 'error', body: JSON.stringify(body),
    headers: { 'content-type': 'application/json', ...(authorization && { authorization }) },
  });
  if (!response.ok) throw new Error(`${method}: ${response.status}`);
  return response.json();
}

// Save the credential before registration so an interrupted run can sign in.
if (!existsSync('pilot.json')) {
  writeFileSync('pilot.json', JSON.stringify({
    handle: 'alex.launi.me', email: 'pilot@example.com', password: randomBytes(32).toString('hex'),
  }), { flag: 'wx' });
}
const pilot = JSON.parse(readFileSync('pilot.json'));
let session;
try {
  session = await rpc('createSession', { identifier: pilot.handle, password: pilot.password });
} catch (error) {
  if (pilot.did || error.message !== 'createSession: 401') throw error;
  const admin = readFileSync('pds', 'utf8').match(/^PDS_ADMIN_PASSWORD=(.+)$/m)[1];
  const { code } = await rpc('createInviteCode', { useCount: 1 }, 'Basic ' + Buffer.from(`admin:${admin}`).toString('base64'));
  session = await rpc('createAccount', { ...pilot, inviteCode: code });
}
if (!/^did:plc:[a-z2-7]{24}$/.test(session.did) || (pilot.did && pilot.did !== session.did)) {
  throw new Error('Unexpected pilot identity');
}
// A bare profile, as Tangled's own onboarding skip writes, so the first login
// reaches the timeline instead of /welcome, whose writes the edge never admits.
const profile = await fetch(`${pds}/xrpc/com.atproto.repo.putRecord`, {
  method: 'POST', redirect: 'error',
  headers: { 'content-type': 'application/json', authorization: `Bearer ${session.accessJwt}` },
  body: JSON.stringify({ repo: session.did, collection: 'org.tangled.actor.profile', rkey: 'self',
    record: { $type: 'org.tangled.actor.profile' } }),
});
if (!profile.ok) throw new Error(`putRecord: ${profile.status}`);
writeFileSync('pilot.tmp', JSON.stringify({ ...pilot, did: session.did }));
renameSync('pilot.tmp', 'pilot.json');
writeFileSync('admin', `KNOT_ADMINS=${session.did}\n`, { flag: 'wx' });
