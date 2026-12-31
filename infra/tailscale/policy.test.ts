import { expect, test } from 'bun:test';
import { rmSync } from 'node:fs';

test.each(['policy', 'dns'])('%s: adopt without writing, reconcile and refuse drift', async kind => {
  const directory = `.alchemy/test-${crypto.randomUUID()}`;
  const dns = kind === 'dns';
  const routes: Record<string, string[]> = { 'other.me': ['100.64.0.9'], 'id.launi.me': ['100.64.0.1'] };
  const patches: unknown[] = [];
  let ignorePatch = false;
  let tag = '"first"';
  let policy = {};
  let address = '100.64.0.1';
  let conflict = false;
  const writes: Array<[string | null, string | null]> = [];
  const server = Bun.serve({ hostname: '127.0.0.1', port: 0, async fetch(req) {
    const path = new URL(req.url).pathname;
    if (path.endsWith('/devices')) return Response.json({ devices:
      ['pakled', 'rex-pakled', 'rubicuniii-rex', 'rex-tellar'].map((name, i) => ({
        name, nodeId: `node-${i}`, authorized: true, isExternal: false, user: 'lamalex@github',
        addresses: [i ? `100.64.1.${i}` : address, `fd7a::${i+1}`],
      })),
    });
    if (path.endsWith('/dns/split-dns')) {
      if (req.method !== 'GET') {
        const body = await req.json();
        patches.push([req.method, req.headers.get('authorization'), body]);
        if (!ignorePatch) Object.assign(routes, body);
      }
      return Response.json(routes);
    }
    if (path.endsWith('/acl/validate')) {
      const { grants } = await req.json() as { grants: { src: string[] }[] };
      return Response.json(grants.some(g => g.src.includes('*'))
        ? { data: [{ errors: ['want: Drop, got: Accept'] }] } : {});
    }
    if (!path.endsWith('/acl')) return new Response(null, { status: 404 });
    if (req.method !== 'GET') {
      writes.push([req.headers.get('authorization'), req.headers.get('if-match')]);
      if (conflict || req.headers.get('if-match') !== tag) return Response.json({ message: 'stale' }, { status: 412 });
      policy = await req.json() as object;
      tag = '"second"';
    }
    return Response.json(policy, { headers: { ETag: tag } });
  }});
  async function run(command: string, approval = '', fails = false, exclusive = false) {
    const child = Bun.spawn(['node_modules/.bin/alchemy', ...command.split(' '), '--config', 'test-stack.ts',
      '--stage', 'test', '--no-input', ...(command.startsWith('plan') ? [] : ['--yes'])], {
      env: { ...process.env, ALCHEMY_DIR: directory, DO_NOT_TRACK: '1', TEST_API_PORT: String(server.port),
        TEST_DNS: dns ? '1' : '0', TAILSCALE_DNS_SINGLE_WRITER: exclusive ? 'confirmed' : '',
        TAILSCALE_DNS_OAUTH_ID_AND_SECRET: '', TAILSCALE_DNS_WRITE_OAUTH_ID_AND_SECRET: '',
        TAILSCALE_DNS_APPROVED_PLAN: dns ? approval : '',
        TAILSCALE_POLICY_OAUTH_ID_AND_SECRET: '', TAILSCALE_POLICY_WRITE_OAUTH_ID_AND_SECRET: '',
        TAILSCALE_APPROVED_PLAN: dns ? '' : approval }, stdout: 'pipe', stderr: 'pipe',
    });
    const [out, err, code] = await Promise.all([
      new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited,
    ]);
    expect(code === 0, out + err).toBe(!fails);
    return out + err;
  }
  try {
    expect(await run('deploy', '', true)).toContain('Cannot adopt');
    const preview = await run('plan --adopt');
    const id = preview.match(/"plan":"([a-f0-9]{64})"/)?.[1];
    expect(id, preview).toBeDefined();
    await run('deploy --adopt', id, false, true);
    expect(writes).toHaveLength(0);
    if (dns) {
      expect(await run('deploy', id, true)).toContain('no atomic If-Match');
      address = '100.64.0.2';
      expect(await run('deploy', id, true, true)).toContain('stale DNS plan');
      address = '100.64.0.1';
      routes['knot.jj.launi.me'] = ['100.64.0.7'];
      expect(await run('plan', '', true)).toContain('Conflicting split DNS');
      delete routes['knot.jj.launi.me'];
      routes['other.me'] = ['100.64.0.8'];
      expect(patches).toHaveLength(0);
      ignorePatch = true;
      expect(await run('deploy', id, true, true)).toContain('read-back mismatch');
      ignorePatch = false;
      await run('deploy', id, false, true);
      const expected = ['PATCH', 'Bearer writer', {
        'jj.launi.me': [address], '_atproto.alex.launi.me': [address],
      }];
      expect(patches).toEqual([expected, expected]);
      expect(routes['other.me']).toEqual(['100.64.0.8']);
      await run('deploy');
      expect(await run('destroy', '', true)).toMatch(/protect/i);
      delete routes['id.launi.me'];
      expect(await run('plan --adopt', '', true)).toContain('Split DNS drift');
      expect(patches).toHaveLength(2);
      return;
    }
    address = '100.64.0.2';
    expect(await run('deploy', id, true)).toContain('stale plan');
    expect(writes).toHaveLength(0);
    address = '100.64.0.1';
    conflict = true;
    await run('deploy', id, true);
    expect(writes).toEqual([['Bearer writer', '"first"']]);
    conflict = false;
    await run('deploy', id);
    expect(policy).toMatchObject({ hosts: { pakled: address } });
    await run('deploy');
    expect(await run('destroy', '', true)).toMatch(/protect/i);
    tag = '"console-edit"';
    expect(await run('plan', '', true)).toContain('Policy drift');
    expect(writes).toHaveLength(2);
  } finally {
    server.stop(true);
    rmSync(directory, { force: true, recursive: true });
  }
}, 60000);
