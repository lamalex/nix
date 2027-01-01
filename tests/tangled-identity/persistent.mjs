import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { randomBytes } from 'node:crypto';
import { resolveTxt } from 'node:dns/promises';
import { login, client_id, origin } from './oauth.mjs';
import { browserLogin } from './browser.mjs';
import { putPocketRecord, readPocketRecord } from '#lib/api/pocket.ts';

const initial = process.argv[2] === 'create';
const tools = process.env.RUSSET_TOOLS && JSON.parse(process.env.RUSSET_TOOLS);
const pds = 'https://id.launi.me';
const index = 'https://index.jj.launi.me';
const knot = 'https://knot.jj.launi.me';
const directory = 'https://plc.jj.launi.me';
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
  const { did } = await post(`${knot}/xrpc/${method}`, {
    name, private: true, defaultBranch: 'main', spindle: 'did:web:mill.jj.launi.me',
  }, `Bearer ${await knotToken(method)}`);
  expected.record = { $type: collection, repo: did, createdAt: new Date().toISOString() };
  await putPocketRecord(client, collection, name, expected.record);
  // Private declarations live in Pocket, so the owner must notify the mill directly.
  const declare = 'org.tangled.ci.declareRepo';
  const response = await fetch(`https://mill.jj.launi.me/xrpc/${declare}`, {
    method: 'POST', headers: { 'content-type': 'application/json',
      authorization: `Bearer ${await knotToken(declare, 'did:web:mill.jj.launi.me')}` },
    body: JSON.stringify({ repo: did }),
  });
  assert.equal(response.status, 200, 'Spindle declaration');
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
  mkdirSync('work/.tangled/workflows', { recursive: true });
  writeFileSync('work/.tangled/workflows/smoke.yml', `
when:
  - event: push
    branch: main
engine: microvm
image: alpine
steps:
  - name: private checkout
    command: |
      set -eu
      test -f /etc/alpine-release
      test ! -e /run/docker.sock
      test ! -e /var/lib/tangled-keys
      test "$(ls /sys/class/net)" = lo
      test ! -e ${process.env.CI_HELLO}
      /usr/local/bin/nix-store --option fallback false --realise ${process.env.CI_HELLO}
      test "$(${process.env.CI_HELLO}/bin/hello)" = 'Hello, world!'
      test -z "\${TANGLED_CLONE_TOKEN:-}"
      test -z "$(git config --local --get-regexp 'extraheader|credential' || true)"
      test "$(git remote get-url origin)" = '${remote}'
      test "$(git hash-object blob)" = "$(git rev-parse HEAD:blob)"
      test "$(curl -sS -o /dev/null -w '%{http_code}' '${remote}/info/refs?service=git-upload-pack')" = 401
      test "$(curl -sS -o /dev/null -w '%{http_code}' -X POST '${remote}/git-receive-pack')" = 403
      test "$(curl -sS -o /dev/null -w '%{http_code}' '${knot}/.well-known/did.json')" = 403
${tools ? `      /usr/local/bin/nix-store --option fallback false --realise ${Object.values(tools).join(' ')}
      export PATH=${tools.node}/bin:${tools.bun}/bin:${tools.postgres}/bin:${tools.temporalCli}/bin:$PATH
      git init -q russet
      git -C russet index-pack --stdin < source.pack
      git -C russet checkout -q --detach "$(cat revision)"
      test "$(git -C russet rev-parse HEAD)" = "$(cat revision)"
      cd russet
      mkdir -p node_modules/.cache/bun
      tar xzf ${tools.packages} -C node_modules/.cache/bun
      bun install --cache-dir "$PWD/node_modules/.cache/bun" --offline --frozen-lockfile
      test -f src/api.ts
      bun run identities:check
      bun run tsc --noEmit --incremental --tsbuildinfofile .tsc-cache/tsconfig.tsbuildinfo
      bun run property
      bun run build
      test -s dist/index.html && test -s dist/d.html || exit 1
      node --max-old-space-size=4096 node_modules/eslint/bin/eslint.js --ignore-pattern 'vision-demo/**' .
      # The guest is Alpine. Use the glibc loader from the pinned Node closure.
      TMPDIR=$(mktemp -d)
      export TMPDIR
      tar xzf ${tools.temporal} -C "$TMPDIR" --strip-components=1
      server="$TMPDIR/temporal-test-server-sdk-typescript-1.26.0"
      printf '%s\\n' '#!/bin/sh' 'exec /nix/store/r3hvhzl5fxhrgn0rfy5g7rda17702pj4-glibc-2.44-57/lib/ld-linux-x86-64.so.2 "$TMPDIR/temporal-test-server" "$@"' > "$server"
      chmod 700 "$server"
      bun run tsx --test --test-concurrency=4 tests/workflows.test.ts tests/domain.test.ts tests/wallet.test.ts tests/providers.test.ts tests/orders.test.ts tests/experiments.test.ts tests/stripe.test.ts tests/completeness.test.ts tests/increase.test.ts tests/checkout.test.ts tests/rate-limits.test.ts tests/recovery.test.ts tests/recurring.test.ts tests/recurring-slo.test.ts tests/cheques.test.ts tests/migrate.test.ts
      bash ../postgres.sh
      cd ..
` : ''}      echo "checked-out-$(git rev-parse HEAD)"
`);
  git('-C', 'work', 'add', 'blob', '.tangled/workflows/smoke.yml', ...(tools ? ['source.pack', 'revision', 'postgres.sh'] : []));
  git('-C', 'work', '-c', 'user.email=pilot@example.com', '-c', 'user.name=Pilot', 'commit', '-qm', 'Pilot');
  git('-C', 'work', 'push', '-q', remote, 'main');
  expected.commit = git('-C', 'work', 'rev-parse', 'HEAD');
  writeFileSync('expected.json', JSON.stringify(expected));
} else {
  git('clone', '-q', remote, 'restored');
  assert.equal(git('-C', 'restored', 'rev-parse', 'HEAD'), expected.commit);
  assert.equal((await fetch(`${remote}/info/refs?service=git-upload-pack`)).status, 401);
}
const repo = expected.record.repo;
const lxm = 'org.tangled.ci.queryPipelines';
const url = `https://mill.jj.launi.me/xrpc/${lxm}?repo=${repo}`;
const anonymous = await fetch(url);
assert.ok([401, 403, 404].includes(anonymous.status));
async function repoToken(lxm) {
  const mint = 'org.tangled.repo.mintToken';
  const { token } = await post(`${knot}/xrpc/${mint}`, {
    repo, aud: 'did:web:mill.jj.launi.me', lxm, exp: Math.floor(Date.now() / 1000) + 55,
  }, `Bearer ${await knotToken(mint, repo)}`);
  return token;
}
let misses = 0;
for (let i = 0; ; i++) {
  const token = await repoToken(lxm);
  const response = await fetch(url, { headers: { authorization: `Bearer ${token}` } });
  // A private read can briefly return 404 even after earlier successful polls.
  if (response.status === 404 && misses++ < 5) { await sleep(2000); continue; }
  assert.equal(response.status, 200, 'Private pipeline query');
  misses = 0;
  const { pipelines } = await response.json();
  const pipeline = pipelines.find(p => p.commit === expected.commit);
  const status = pipeline?.workflows[0].status;
  if (status === 'success' || (tools && status === 'failed')) {
    const logs = 'org.tangled.ci.subscribePipelineLogs';
    const socket = new WebSocket(`wss://mill.jj.launi.me/xrpc/${logs}?repo=${repo}&pipeline=${pipeline.id}`,
      ['tangled.token', await repoToken(logs)]);
    socket.binaryType = 'arraybuffer';
    await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => socket.close(), 15000);
      socket.onmessage = ({ data }) => {
        if (status === 'failed') {
          // Report only known markers, never forward raw private workflow logs.
          const markers = Buffer.from(data).toString().match(/(?:Starting|Passed) [a-z-]+\.sh|deadlock detected|listener startup must not connect to Temporal|no review|no space left on device|out of memory|ERR_ASSERTION|ETIMEDOUT/gi);
          if (markers) console.error(markers.join('; '));
          return;
        }
        if (Buffer.from(data).includes(`checked-out-${expected.commit}`)) {
          resolve();
          socket.close();
        }
      };
      socket.onclose = () => {
        clearTimeout(timeout);
        reject(new Error(status === 'failed' ? 'Spindle: failed' : 'Missing guest output in private log replay'));
      };
    });
    break;
  }
  assert.ok(i < (tools ? 1400 : 45) && (!pipeline || ['pending', 'running'].includes(status)), `Spindle: ${status}`);
  await sleep(2000);
}
console.log('Verified private Spindle workflow for the pushed commit');
if (initial && tools) console.log('Verified offline Russet build, lint, unit, workflow and PostgreSQL integration checks');
console.log(initial ? 'Created private repository and Pocket record' : 'Recovered account, Pocket record and exact Git commit after reboot');
