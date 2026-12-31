# Tailscale policy with Alchemy

Run from this directory with Bun, Node and Nix. Supply `TAILSCALE_POLICY_OAUTH_ID_AND_SECRET`
as `client-id:secret` through your secret manager for all live commands. The OAuth
client needs `policy_file:read`, `devices:core:read` and `devices:posture_attributes:read`.

```sh
env -u TAILSCALE_POLICY_OAUTH_ID_AND_SECRET bun install --frozen-lockfile --ignore-scripts
bun run check
bun test  # disposable local API and isolated state
bun run plan
```

The Alchemy provider uses Distilled to resolve device addresses for
[the Nix policy](../../pkgs/tailnet/policy.nix), compare top-level sections and
ask Tailscale to validate the candidate. A second validation deliberately adds
a wildcard grant to check that denial failures reach the client. Neither request
installs a policy. The preview fails if the live policy ETag changes during the run.

## Adopt before applying

1. Choose one durable checkout for policy management. `bun run plan` previews
   adoption on first use. `bun run adopt` records the existing tailnet and ETag
   in local `.alchemy/` state without replacing the policy. Back up this directory
   privately. Don't use the standalone Nix writer alongside Alchemy.
2. Run `TAILSCALE_SHOW_DIFF=1 bun run plan` privately to review every changed
   section. Devices in `blocked` must leave the tailnet or receive only
   `tag:retired` before cutover. Untagged owner devices inherit owner grants.
3. Save a private copy of the original policy, including comments, and verify
   independent recovery access. Applying replaces the entire file. Only after
   approval, set `TAILSCALE_APPROVED_PLAN` to the reviewed plan ID and inject
   `TAILSCALE_POLICY_WRITE_OAUTH_ID_AND_SECRET` separately (`policy_file`,
   `devices:core:read`, `devices:posture_attributes`). Run `bun run apply` once.
   Remove the write credential and approval afterwards. Verify SSH and Rex
   from a second client. DNS and enrollment are separate.

The provider revalidates the resolved policy, compares the approved ID, sends
`If-Match` and checks the stored policy and ETag. A console edit stops planning,
even with `--adopt`. For drift or an uncertain write, inspect the live policy
before retrying. Reconcile intentional edits into Nix, archive the old state,
then adopt from a fresh checkout and review a new plan. Never use `destroy`
to reset policy state. The resource rejects deletion.

## Split DNS runs independently

The `TailnetDNS` stack routes `jj.launi.me` (including its children),
`id.launi.me` and `_atproto.alex.launi.me` to Pakled's tailnet IPv4. It
doesn't serve records, change MagicDNS or replace global nameservers. These
routes affect the tailnet; the access policy controls who can reach Pakled.

Use `TAILSCALE_DNS_OAUTH_ID_AND_SECRET` with `dns:read` and `devices:core:read`
for DNS commands. Run `bun run dns:plan` to preview, then `bun run dns:adopt`
to save a local fingerprint without writing DNS. Run `TAILSCALE_SHOW_DIFF=1
bun run dns:plan` privately to review existing mappings and proposed changes.
Changes to owned routes stop planning. Resolve conflicting child routes manually.
After drift, inspect the live routes and archive state before fresh adoption.

**Leave writes off if another writer is possible.** The [Tailscale API](https://api.tailscale.com/api/v2?output=openapi)
does not document conditional DNS writes. A concurrent change to the same suffix
after the final read can be lost. A single-writer confirmation is not a lock.

Before cutover, save the existing routes and verify Pakled answers the five
hostnames and handle TXT directly over TCP and UDP from an authorized client.
Only after separate approval and excluding other writers, supply the reviewed
`TAILSCALE_DNS_APPROVED_PLAN`, `TAILSCALE_DNS_SINGLE_WRITER=confirmed` and a
separate `TAILSCALE_DNS_WRITE_OAUTH_ID_AND_SECRET` with `dns` scope for one
`bun run dns:apply`. The provider sends one PATCH for changed suffixes only,
without automatic retries, and reads them back. If uncertain, inspect before
retrying. Verify resolution from Mac and phone; restore only the saved mappings
in the console if needed. Destroy and automatic removal are disabled.
