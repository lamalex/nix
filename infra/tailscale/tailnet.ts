import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { isIP } from 'node:net';
import { isDeepStrictEqual } from 'node:util';
import * as TS from '@distilled.cloud/tailscale';
import { Effect } from 'effect';

export const config: {
  tailnet: string;
  owner: string;
  destinations: string[];
  retired: string[];
  splitDns: { resolver: string; suffixes: string[] };
  policy: { grants: unknown[]; tests: unknown[] };
} = JSON.parse(execFileSync('nix', ['eval', '--json', '--file', '../../pkgs/tailnet/policy.nix'], {
  encoding: 'utf8', env: Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('TAILSCALE_'))),
}));

// SDK errors can include HTTP request details. Keep them out of Alchemy logs.
export const apiFailure = (error: { _tag: string }) => Effect.die(new Error(`Tailscale: ${error._tag}`));

export const inventory = Effect.fn('tailnet.inventory')(function* (destinations: string[]) {
  const { devices } = yield* TS.listTailnetDevices({ tailnet: config.tailnet, fields: 'all' });
  if (!devices) throw new Error('Incomplete Tailscale inventory');
  const hosts: Record<string, string> = {};
  const blocked: string[] = [];
  for (const device of devices) {
    const name = device.name?.split('.')[0];
    if (!name || !device.nodeId) throw new Error('Missing device identity');
    const digest = createHash('sha256').update(device.nodeId).digest('hex');
    if (config.retired.includes(digest) && !isDeepStrictEqual(device.tags, ['tag:retired'])) {
      blocked.push(name);
    }
    if (!destinations.includes(name)) continue;
    if (!device.authorized || device.isExternal !== false || device.tags?.length || device.user !== config.owner) {
      throw new Error(`Unexpected ownership or authorization for ${name}`);
    }
    for (const address of device.addresses ?? []) {
      const alias = isIP(address) === 4 ? name : `${name}-v6`;
      if (!isIP(address) || hosts[alias]) throw new Error(`Invalid or ambiguous address for ${alias}`);
      hosts[alias] = address;
    }
  }
  for (const name of destinations) {
    if (!hosts[name] || !hosts[`${name}-v6`]) throw new Error(`Missing addresses for ${name}`);
  }
  return { devices, hosts, blocked };
});
