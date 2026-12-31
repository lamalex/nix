import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import * as TS from '@distilled.cloud/tailscale';
import { Resource, Stack, RemovalPolicy, localState } from 'alchemy';
import { Unowned } from 'alchemy/AdoptPolicy';
import { isResolved } from 'alchemy/Diff';
import * as Provider from 'alchemy/Provider';
import { Effect, Layer, Redacted } from 'effect';
import * as FetchHttpClient from 'effect/http/FetchHttpClient';

import { apiFailure, config, inventory } from './tailnet';

const snapshot = Effect.fn('tailnet.snapshot')(function* (tailnet: string) {
  if (tailnet !== config.tailnet) throw new Error('Cannot change the managed tailnet');
  const { eTag, body } = yield* TS.getPolicyFile({ tailnet, accept: 'application/json' });
  if (!eTag || !/^"[^"\s]+"$/.test(eTag)) throw new Error('Expected a strong policy ETag');
  return { version: { tailnet, eTag }, live: JSON.parse(body) };
});

const preview = Effect.fn('tailnet.preview')(function* (tailnet: string, stored: Version | undefined) {
  const { version, live } = yield* snapshot(tailnet);
  checkVersion(stored, version);
  const { devices, hosts, blocked } = yield* inventory(config.destinations);

  const candidate = { ...config.policy, hosts: Object.fromEntries(Object.entries(hosts).sort()) };
  const result = yield* TS.validateAndTestPolicyFile({ tailnet, body: JSON.stringify(candidate) });
  if (Object.keys(result).length) throw new Error('Tailscale rejected the candidate policy');

  // A negative control: prove the SDK reports failing tests even on HTTP 200.
  const wildcard = { src: ['*'], dst: ['*'], ip: ['*'] };
  const control = yield* TS.validateAndTestPolicyFile({
    tailnet, body: JSON.stringify({ ...candidate, grants: [...candidate.grants, wildcard] }),
  });
  const failures = control.data?.flatMap(row => row.errors ?? []) ?? [];
  if (!failures.length || !failures.every(error => error.includes('want: Drop, got: Accept'))) {
    throw new Error('Wildcard control did not produce the expected denial failures');
  }
  const after = yield* snapshot(tailnet);
  if (after.version.eTag !== version.eTag) throw new Error('Policy changed during preview; run again');

  const changed = Array.from(new Set([...Object.keys(live), ...Object.keys(candidate)]))
    .filter(key => !isDeepStrictEqual(live[key], Reflect.get(candidate, key)));
  const plan = createHash('sha256').update(JSON.stringify([version, candidate])).digest('hex');
  console.log('Read-only preview:', JSON.stringify({
    devices: devices.length, changed, tests: candidate.tests.length,
    wildcardFailures: failures.length,
    blocked: blocked.sort(),
    plan: changed.length && !blocked.length ? plan : undefined,
  }));
  if (process.env.TAILSCALE_SHOW_DIFF === '1') {
    for (const key of changed) console.log(key, JSON.stringify({ live: live[key], desired: Reflect.get(candidate, key) }, null, 2));
  }
  return { version, candidate, plan, blocked, changed };
});

type Version = { tailnet: string; eTag: string };
type Policy = Resource<'Tailscale.Policy', { tailnet: string }, Version>;
const Policy = Resource<Policy>('Tailscale.Policy');

function credentials(write: boolean) {
  const key = write ? 'TAILSCALE_POLICY_WRITE_OAUTH_ID_AND_SECRET' : 'TAILSCALE_POLICY_OAUTH_ID_AND_SECRET';
  const [clientId, secret] = (process.env[key] ?? '').split(':');
  if (!clientId || !secret) throw new Error(`Missing ${key}`);
  return TS.fromClientCredentials({
    clientId, clientSecret: Redacted.make(secret),
    scope: write ? 'policy_file devices:core:read devices:posture_attributes'
      : 'policy_file:read devices:core:read devices:posture_attributes:read',
  });
}

function checkVersion(stored: Version | undefined, current: Version) {
  if (!isDeepStrictEqual(stored, current)) throw new Error('Policy drift: inspect live policy before re-adopting');
}

export function policyStack(auth = credentials) {
  const client = (write = false) => auth(write).pipe(Layer.provideMerge(FetchHttpClient.layer));
  const provider = Provider.succeed(Policy, {
    read: ({ olds, output }) => Effect.gen(function* () {
      const { version } = yield* snapshot(olds.tailnet);
      if (!output) return Unowned(version);
      checkVersion(output, version);
      return version;
    }).pipe(Effect.provide(client()), Effect.catch(apiFailure)),
    diff: ({ output, news }) => Effect.gen(function* () {
      if (!isResolved(news) || news.tailnet !== config.tailnet) throw new Error('Cannot change the managed tailnet');
      const { changed } = yield* preview(config.tailnet, output);
      return { action: changed.length ? 'update' : 'noop' } as const;
    }).pipe(Effect.provide(client()), Effect.catch(apiFailure)),
    reconcile: ({ news, olds, output }) => Effect.gen(function* () {
      const { tailnet } = news;
      const { version, candidate, plan, blocked, changed } = yield* preview(tailnet, output).pipe(Effect.provide(client()));
      // Alchemy forces an update on cold adoption. Record only the baseline.
      if (!olds || !changed.length) return version;
      if (blocked.length) throw new Error('Retired devices still inherit access');
      if (process.env.TAILSCALE_APPROVED_PLAN !== plan) throw new Error('Missing or stale plan approval');
      const saved = yield* TS.setPolicyFile({
        tailnet, accept: 'application/json', ifMatch: version.eTag, body: JSON.stringify(candidate),
      }).pipe(Effect.provide(client(true)));
      const after = yield* snapshot(tailnet).pipe(Effect.provide(client()));
      if (saved.eTag !== after.version.eTag || !isDeepStrictEqual(after.live, candidate)) {
        throw new Error('Policy read-back mismatch; inspect before retrying');
      }
      return after.version;
    }).pipe(Effect.catch(apiFailure)),
    delete: () => Effect.die(new Error('Cannot delete the tailnet policy')),
  });

  return Stack('Tailnet', { providers: provider, state: localState() }, Effect.gen(function* () {
    yield* Policy('Policy', { tailnet: config.tailnet }).pipe(RemovalPolicy.protect());
  }));
}
