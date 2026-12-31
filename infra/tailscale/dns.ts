import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import * as TS from '@distilled.cloud/tailscale';
import { Resource, Stack, RemovalPolicy, localState } from 'alchemy';
import { Unowned } from 'alchemy/AdoptPolicy';
import * as Provider from 'alchemy/Provider';
import { Effect, Layer, Redacted } from 'effect';
import * as FetchHttpClient from 'effect/http/FetchHttpClient';
import { apiFailure, config, inventory } from './tailnet';

const { tailnet, splitDns: { resolver, suffixes } } = config;
type Baseline = { tailnet: string; digest: string };
type SplitDNS = Resource<'Tailscale.SplitDNS', { tailnet: string }, Baseline>;
const SplitDNS = Resource<SplitDNS>('Tailscale.SplitDNS');

function credentials(write: boolean) {
  const key = write ? 'TAILSCALE_DNS_WRITE_OAUTH_ID_AND_SECRET' : 'TAILSCALE_DNS_OAUTH_ID_AND_SECRET';
  const [clientId, secret] = (process.env[key] ?? '').split(':');
  if (!clientId || !secret) throw new Error(`Missing ${key}`);
  return TS.fromClientCredentials({ clientId, clientSecret: Redacted.make(secret),
    scope: write ? 'dns' : 'dns:read devices:core:read' });
}

// Hash only owned routes. Changes elsewhere must neither block nor be overwritten.
const snapshot = Effect.fn('dns.snapshot')(function* () {
  const routes = yield* TS.getSplitDns({ tailnet });
  for (const key of Object.keys(routes)) {
    const name = key.toLowerCase().replace(/\.$/, '');
    if (suffixes.some(s => name.endsWith(`.${s}`) || (name === s && key !== s))) {
      throw new Error('Conflicting split DNS route; review more specific or noncanonical names');
    }
  }
  const live = Object.fromEntries(suffixes.map(s => [s, routes[s] ?? null]));
  const digest = createHash('sha256').update(JSON.stringify(live)).digest('hex');
  return { live, baseline: { tailnet, digest } };
});

function check(stored: Baseline | undefined, current: Baseline) {
  if (!isDeepStrictEqual(stored, current)) throw new Error('Split DNS drift; inspect before re-adopting');
}

const preview = Effect.fn('dns.preview')(function* (stored: Baseline | undefined) {
  const { hosts, blocked } = yield* inventory([resolver]);
  const { baseline, live } = yield* snapshot();
  check(stored, baseline);
  const target = [hosts[resolver]];
  const changed = suffixes.filter(s => !isDeepStrictEqual(live[s], target));
  const patch = Object.fromEntries(changed.map(s => [s, target]));
  const plan = createHash('sha256').update(JSON.stringify([baseline, patch])).digest('hex');
  console.log('Split DNS preview:', JSON.stringify({ resolver, changed, blocked,
    plan: changed.length && !blocked.length ? plan : undefined }));
  if (process.env.TAILSCALE_SHOW_DIFF === '1') console.log(JSON.stringify({ live, patch }, null, 2));
  return { baseline, live, patch, blocked, plan, changed };
});

export function dnsStack(auth = credentials) {
  const client = (write = false) => auth(write).pipe(Layer.provideMerge(FetchHttpClient.layer));
  const provider = Provider.succeed(SplitDNS, {
    read: ({ output }) => Effect.gen(function* () {
      const { baseline } = yield* snapshot();
      if (!output) return Unowned(baseline);
      check(output, baseline);
      return baseline;
    }).pipe(Effect.provide(client()), Effect.catch(apiFailure)),
    diff: ({ output }) => Effect.gen(function* () {
      const { changed } = yield* preview(output);
      return { action: changed.length ? 'update' : 'noop' } as const;
    }).pipe(Effect.provide(client()), Effect.catch(apiFailure)),
    reconcile: ({ olds, output }) => Effect.gen(function* () {
      const { baseline, live, patch, blocked, plan, changed } = yield* preview(output);
      if (!olds || !changed.length) return baseline;
      if (blocked.length) throw new Error('Retired devices still inherit access');
      if (process.env.TAILSCALE_DNS_APPROVED_PLAN !== plan) throw new Error('Missing or stale DNS plan');
      // Split DNS has no If-Match. A final GET cannot exclude another writer.
      if (process.env.TAILSCALE_DNS_SINGLE_WRITER !== 'confirmed') {
        throw new Error('DNS writes disabled: no atomic If-Match; confirm exclusive access first');
      }
      check(baseline, (yield* snapshot()).baseline);
      yield* TS.updateSplitDns({ tailnet, body: patch }).pipe(TS.Retry.none, Effect.provide(client(true)));
      const after = yield* snapshot();
      if (!isDeepStrictEqual(after.live, { ...live, ...patch })) {
        throw new Error('Split DNS read-back mismatch; inspect before retrying');
      }
      return after.baseline;
    }).pipe(Effect.provide(client()), Effect.catch(apiFailure)),
    delete: () => Effect.die(new Error('Cannot delete split DNS routes')),
  });
  return Stack('TailnetDNS', { providers: provider, state: localState() }, Effect.gen(function* () {
    yield* SplitDNS('Tangled', { tailnet }).pipe(RemovalPolicy.protect());
  }));
}
