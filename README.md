# nix

Personal macOS configuration built with `nix-darwin`, `home-manager`, and `nix-homebrew`.

## Bootstrapping

1. Install Apple's command line tools so `git` is available:

   ```sh
   xcode-select --install
   ```

2. Install Determinate Nix:

   https://install.determinate.systems/determinate-pkg/stable/Universal

3. Generate an SSH key and add the public key as a deploy key to the `nex` repo:

   ```sh
   mkdir -p ~/.ssh
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_nex -C "$(whoami)@$(scutil --get LocalHostName)-nex"
   pbcopy < ~/.ssh/id_ed25519_nex.pub
   ```

4. Clone this repo into `~/Code/nix` and enter it:

   ```sh
   git clone <repo-url> ~/Code/nix
   cd ~/Code/nix
   ```

5. Apply the host configuration:

   ```sh
   sudo nix run --inputs-from . nix-darwin#darwin-rebuild -- switch --flake path:$PWD#<host>
   ```

Use one of the currently-defined hosts for `<host>`:

- `ferenginar`
- `andoria`
- `rubicuniii`

After the first switch, run the same `darwin-rebuild` command from the repo root whenever you want to apply changes.

## Amp

`rubicuniii` installs pinned Amp desktop and CLI releases through
`programs.amp`. Amp's built-in updates stay disabled because applications in
the Nix store are immutable. `nix flake update` updates flake inputs, not the
Amp pins.

From this checkout, check for or prepare updates to both pins:

```sh
nix run path:$PWD#update-amp -- --check
nix run path:$PWD#update-amp
```

After applying a configuration with Amp enabled, `update-amp` is also on PATH.
The updater reads Amp's official desktop and CLI release endpoints, downloads
and builds each newer release, and verifies its code signature, Amp signing
identity, and version before changing `pkgs/amp-desktop/source.json` or
`pkgs/amp-cli/source.json`. If validation fails, neither pin changes. Review
the pin changes, run `sudo darwin-rebuild switch --flake .#rubicuniii`, then
fully quit and reopen Amp.

## Rex

Personal Macs install the pinned Rex app, bundled local server, and `rex` CLI
through `programs.rex`. Apply the host configuration as above, then open `Rex`
from Applications. Rex requires macOS 15 or newer.

Bash, Zsh, and Fish preserve Rex's `REX_BIN_DIR` at the front of `PATH` so
terminals use the CLI supplied by their server. Rex works without an initial
configuration file; custom settings can go in `~/.config/rex/init.lua`.

Build just the package without switching the system:

```sh
nix build path:$PWD#rex
```

Automatic app updates stay disabled so the app and CLI remain pinned together
and can be restored by a system rollback. `nix flake update` updates flake inputs;
it does not change the Rex pin.

From this checkout, check for or prepare a Rex update:

```sh
nix run path:$PWD#update-rex -- --check
nix run path:$PWD#update-rex
```

After applying a configuration with Rex enabled, `update-rex` is also on PATH.
Run it from this checkout (or pass the checkout directory as an argument).
The command reads Rex's snapshot feed by default. Personal machines use the
separate preview pin; update or check it with `update-rex --channel preview`
(add `--check` to check without changing it). Each channel keeps its own pin.

The updater downloads the latest full DMG from the selected feed, builds it
with the flake's locked nixpkgs, and verifies the app's signatures, Superlogical
signing identity, bundle version, and CLI before updating the selected pin
(`pkgs/rex/source.json` or `pkgs/rex/preview.json`).
If validation fails, the pin stays unchanged. It does not switch the system or
restart Rex.

Review the pin change, then apply the host configuration as above. To restore
the previous retained system generation, quit Rex and run:

```sh
sudo darwin-rebuild --rollback
```

Reopen Rex afterward so its app and server use the restored version. Retain old
system generations for rollback; Rex settings and session data are not rolled
back by Nix.

## NixOS installers

Build a host's x86_64 installer ISO through Determinate Nix's native Linux
builder:

```sh
nix build path:$PWD#packages.x86_64-linux.pakled-iso  # or tellar-iso
```

The ISO is written under `result/iso/`. Boot it on the host, connect Ethernet,
and run `install-pakled` or `install-tellar`.

To work on the live system remotely first, run `join-tailnet` at its console
and open the login link or QR code. It joins as an ephemeral `tag:installer`
node named `genesis`, which leaves the tailnet after shutdown. Only the owner
can reach it, with `ssh nixos@genesis` (your 1Password keys) or
`rex --server genesis`. From there you can also install
the current `main` without reflashing:

```sh
sudo nix run github:nix-community/disko -- --mode disko --flake github:lamalex/nix#Tellar
sudo nixos-install --flake github:lamalex/nix#Tellar --no-root-passwd
```

The live system's SSH host key is new on every boot, so check its fingerprint
on the console the first time.

The command erases the disk named in the host's `disk-config.nix`. It refuses
a missing or USB-backed disk and requires typing the device name to confirm.
It installs the console-only configuration, copies this flake to
`~/Code/nix`, and prompts for the `alexlauni` console password. SSH
public-key login is preconfigured.

After the first boot, join Pakled to the tailnet interactively:

```sh
sudo tailscale up
```

Tellar joins with a tag instead; see [Tellar](#tellar-spindle-executor).

### Tailnet policy

Edit [the complete policy](pkgs/tailnet/policy.nix) here, independently of
host activation. Neither rebuilding a host nor running flake checks changes
the tailnet. DNS, device enrollment and credentials are managed separately.

Use the [Alchemy provider](infra/tailscale/README.md) for stateful adoption
and drift protection. The standalone commands below are an alternative;
do not use both writers on the same tailnet.

```sh
nix build --no-link .#checks.x86_64-linux.tailnet  # or aarch64-darwin
nix run .#tailnet
```

For the second command, supply `TAILSCALE_POLICY_OAUTH_ID_AND_SECRET` at
runtime as `client-ID:client-secret` from a secret manager. Use only
`policy_file:read`, `devices:core:read` and `devices:posture_attributes:read`.
The command resolves the named hosts, runs Tailscale's policy tests and
prints the live diff. Keep that output private. Every untagged node owned
by the login inherits its grants, including future enrollments.

Before cutover, confirm independent recovery access, save a private copy of
the current policy and ensure no other automation writes it. Planning exits
nonzero while any retired enrollment remains without the sole tag
`tag:retired`. Remove those enrollments separately or provision that tag
before assigning it. The check uses SHA-256 of the API's `nodeId` (no newline),
not the device name. Tagging changes ownership; this command never tags nodes.

Only after reviewing the diff, use `nix run .#tailnet -- --apply PLAN_ID`
with the printed ID and a separate `TAILSCALE_POLICY_WRITE_OAUTH_ID_AND_SECRET`
(`policy_file`, `devices:core:read`, `devices:posture_attributes`). This
replaces the whole policy, including any console-only rules and comments.
It revalidates, rejects stale plans, uses `If-Match` and checks the saved
policy. Verify SSH and Rex from a second client before enabling ingress.
For recovery, restore the saved policy in the Tailscale console.

### Pakled Rex remote access

Pakled runs a personal Rex server for `alexlauni` at boot, including when
logged out. Rex's built-in Tailscale joins as a separate device named
`rex-pakled`; it does not replace Pakled's existing Tailscale connection.
After applying the NixOS configuration, sign in to that Rex device once:

```sh
rex server status
journalctl --user -u rex
```

Open the sign-in URL shown by the status command or service log and approve
the new device in Tailscale. The tailnet needs MagicDNS and HTTPS certificates
enabled. In Rex on a Mac, choose **Add Remote Host…** and enter
`https://rex-pakled.<tailnet>.ts.net` (using your tailnet's actual name).
Only the Tailscale user who owns the Rex device can connect by default.

### Amp runners on Pakled and Tellar

After switching a host, log in once as the dedicated service user. Open the
login URL on your own device. The service waits for the workspace directory
so it won't try to register before login.

```sh
sudo -Hu amp-runner sh -c 'cd "$HOME" && amp login && mkdir -p workspace'
sudo systemctl start amp-runner
systemctl status amp-runner
```

Select `pakled` or `tellar` in Amp. Threads start in `/var/lib/amp-runner/workspace`,
not your personal checkout. They run as `amp-runner`, without sudo or your
SSH keys. Treat threads as trusted: they share the runner account, including
its Amp credentials and the host's network access. No inbound port is needed.
Update the CLI through the nixpkgs pin. Stop the service before logging out.

### Pakled Tangled pilot

`container@tangled` starts on boot. The container has loopback only, its own
DNS and a private CA. The pilot uses `alex.launi.me` for the handle,
`id.launi.me` for the PDS and `jj.launi.me` for Tangled. The VM test uses
the [host gateway](hosts/nixos/Pakled/ingress.nix) with a test CA, an
admitted client and a separate LAN. It does not join Tailscale, verify
user grants or contact Let's Encrypt. Do not add a network
interface or forward ports into the container: the pilot allows
local addresses for Knot and Hydrant. Use synthetic accounts and data only.

On a Linux builder with nested KVM, rehearse first boot and recovery without
activating anything on the host:

```sh
nix build --no-link -L .#checks.x86_64-linux.ci-cache
nix build --no-link -L .#checks.x86_64-linux.tangled-services
```

After applying the Pakled configuration, run the following on Pakled. The
first command creates a synthetic account through a single-use PDS invite,
sets its DID as the Knot administrator and starts Knot. Until then Knot stays
off. Running it again leaves the existing administrator alone.

```sh
sudo nixos-container run tangled -- systemctl start tangled-bootstrap
sudo nixos-container run tangled -- systemctl is-active plc pds hydrant pocket bobbin knot tangled-web spindle spindle-executor
sudo nixos-container run tangled -- curl -fsS --cacert /run/tangled/root.crt https://jj.launi.me/oauth-client-metadata.json
```

The container keeps PostgreSQL, service data, TLS state and root-only
`/var/lib/tangled-keys` under its persistent root. The keys directory includes
`pilot.json` with the generated login. Never commit it or paste it into logs.
Stop `container@tangled` before taking a consistent, encrypted copy of the
whole container root. Restore data and keys together. Rolling back NixOS does
not roll back the databases. No off-host backup is configured.

#### Spindle pilot

The closed mill at `did:web:mill.jj.launi.me` uses the existing Knot admin.
The executor connects over loopback. Only the executor needs KVM; the mill
and executor share a Unix account for private log storage. The guest gets
only loopback and no Docker socket. One job runs at a time with two vCPUs
and 1536 MiB. Cloud workers are not configured.

Use `engine: microvm` and `image: alpine`. Leave `clone` unset for a shallow
checkout of the pushed commit. For a trusted push, Spindle supplies a temporary
repository token to Git during checkout only. The guest verifies Knot's TLS
certificate using the container's public CA. Two VM socket ports provide the
CA and a dedicated Git read listener. Neither grants general network access.
Workflow steps cannot use the clone token for later fetches. Git LFS and
external submodules are outside this pilot. Use `clone: { skip: true }` for
jobs that do not need source files.

On an existing installation do not bootstrap or pin again. The certificate
must cover `mill.jj.launi.me` before HTTPS can start with the new config.
The existing `jj.launi.me` split DNS suffix includes the mill.

#### Native Nix cache

Pakled seeds GNU Hello from [pinned upstream files](pkgs/ci-tools.nix) at
system build time. `ci-cache.service` imports the requested store paths into
an isolated store, verifies signatures against the NixOS cache key, and
atomically selects a verified binary cache under `/var/lib/ci-cache/public`.
Rebooting checks the existing generation without contacting peers. Old
generations remain on disk. The Tangled container mounts the published
directory read-only. Guests read it through Spindle's VSOCK proxy, without
access to peer addresses, the host store or a signing key.

[The three-VM test](tests/ci-cache.nix) shows how to configure separate
publishers and a worker using [the cache module](modules/nixos/ci-cache.nix).
`roots` are exact store paths; `sources` are operator-selected Nix caches.
Omitting `peer` disables serving on the host, as on Pakled. Only enable it
on a private interface after restricting TCP 5050 to enrolled readers. The
static HTTP listener relies on the overlay for encryption and authentication.
The test network models that boundary without changing Tailscale policy.

#### Russet offline CI rehearsal

On an x86-64 Linux builder with nested KVM, run the opt-in pilot from this
checkout. Use a private, disk-backed temporary directory outside the flake.
Use a reviewed Russet checkout with all immediate parents available. The
interface check compares committed files against every parent before generation.

```sh
(
  set -eo pipefail
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  tip=$(git -C ../russet rev-parse HEAD)
  git -C ../russet rev-list --objects --no-object-names --no-walk "$tip" "$tip^@" |
    git -C ../russet pack-objects --stdout > "$scratch/source.pack"
  bash tests/tangled-identity/russet.sh "$scratch/source.pack" "$tip"
)
```

The [preparation script](tests/tangled-identity/russet.sh) checks the three
reviewed install inputs and `.github/workflows/ci.yml` against pinned hashes.
It fetches public dependencies with lifecycle scripts
disabled. It checks the Temporal time-skipping server archive against the
[1.42.0 release](https://github.com/temporalio/sdk-java/releases/tag/v1.42.0)
digest before caching it alongside the Bun packages and signed Node, Bun,
PostgreSQL 17 and Temporal CLI closures. When updating dependencies or CI,
review the shard commands and checkout guard, install hashes,
runtime paths, Node's glibc loader and the Temporal SDK cache filename together.

The disposable private repository receives the source pack at runtime to
compensate for Spindle's shallow checkout. The 4 GiB guest checks out the
original commit, installs offline, checks Harmon interfaces and TypeScript,
runs property tests, builds both web entries and lints the app excluding
`vision-demo`. It then runs Russet's unit and workflow tests with Temporal's
time-skipping server on loopback.

The [integration runner](tests/tangled-identity/russet-postgres.sh) runs the
six integration shards from that revision's CI matrix sequentially. Each
shard gets a fresh PostgreSQL cluster, Temporal development server, API,
worker and dispatcher. The guest runs core and wallet-and-orders test files
one at a time, keeping concurrency within each test and all deadlines intact.
It runs the isolation file from wallet-and-orders separately with fresh
PostgreSQL and its own API, without Temporal or a dispatcher draining the outbox.
The split shard also checks checkout permissions as
a non-owner and runs database properties against a separate database. Trust
authentication and disabled durability are only for this disposable guest.
Only the nested rehearsal raises the workflow timeout to 45 minutes. It
does not migrate Russet or replace GitHub checks.

#### Tailnet gateway (enabled on Pakled)

Pakled starts both listeners at boot once enrolled. On a replacement host,
set `services.tangledIngress.enable = false` until steps 1 and 2 are complete.
Do not repeat bootstrap or pinning on an enrolled host.

1. Verify recovery access, the owner-only Tailscale grants for TCP 443 and
   TCP/UDP 53, and that `tailscale ip -4` matches the address in
   [Pakled's configuration](hosts/nixos/Pakled/default.nix). The firewall
   checks the incoming interface, not the caller's identity. Do not enable
   ingress with the default allow-all tailnet policy.
2. Provision a Cloudflare token scoped to `launi.me` with Zone Read and DNS
   Edit. Store only the raw token in `/var/lib/secrets/tangled-cloudflare-token`
   on Pakled, owned by root, mode 0600, outside Git and the Nix store.
   Enabling `services.tangledIngress.enable` and switching accepts Let's
   Encrypt's terms, publishes temporary DNS-01 TXT records and discloses the
   six certificate names in public transparency logs. No public A/AAAA or
   inbound HTTP is required. Renewal uses public DNS and restarts HTTPS.
3. After the approved switch and container bootstrap, check certificate
   issuance, then explicitly pin the container CA and administrator DID:

   ```sh
   sudo systemctl start acme-order-renew-jj.launi.me.service
   sudo systemctl start tangled-pin.service
   sudo systemctl start tangled-https.service tangled-dns.service
   ```

   Both listeners start on subsequent boots. HTTPS requires a trusted chain
   covering all six names. The pin under `/var/lib/tangled-ingress` survives
   restarts. If the CA or DID changes, stop both listeners and verify the new
   identity before archiving the old pin directory and repeating enrollment.
4. From an authorized peer, query Pakled directly for the six A records and
   `_atproto.alex.launi.me` TXT over TCP and UDP. Check HTTPS with `curl --resolve`
   and normal trust before routing `jj.launi.me`, `id.launi.me` and
   `_atproto.alex.launi.me` to Pakled with Tailscale split DNS.
   Verify login on Mac and phone, and denial from LAN and unauthorized nodes.
   For rollback, undo those three DNS routes, stop both listeners and switch
   back to the disabled configuration. Leave the isolated container data intact.

### Tellar Spindle executor

Tellar runs a second executor for [Pakled's mill](#spindle-pilot), plus its
own Rex server (`rex-tellar`) and [Amp runner](#amp-runners-on-pakled-and-tellar).
The executor dials `wss://mill.jj.launi.me/mill` through Pakled's tailnet
gateway and runs jobs in the same NIC-less Alpine guests. Each guest reaches
only three host sockets: a relay that forwards Git clone reads to Knot
through the gateway and refuses everything else, that relay's local CA, and
a loopback replica of the signed tool cache.

Finished logs go to Garage on Pakled, served inside the tailnet as
`https://s3.jj.launi.me` (bucket `spindle.logs`). The mill reads only that
store, so logs from jobs that ran before the switch stay in
`/var/lib/spindle-artifacts` in the container but no longer show in the UI.
`garage-setup` creates one key per Spindle node. The executor stays stopped
until both files below exist on Tellar (root, 0600):

1. `/var/lib/secrets/spindle-executor.token`, from
   `sudo nixos-container run tangled -- cat /var/lib/spindle/tellar.token` on Pakled.
2. `/var/lib/secrets/spindle-artifacts.env`, from `sudo cat /var/lib/spindle-s3/tellar.env` on Pakled.

Enroll with `sudo tailscale up --advertise-tags=tag:spindle-executor`. The
[tailnet policy](pkgs/tailnet/policy.nix) lets that tag reach only Pakled's
HTTPS and DNS, and lets only the owner SSH to Tellar. Rex enrolls
`rex-tellar` separately; add it to the policy's `rex` list and
`destinations` once it exists. Update with
`sudo nixos-rebuild switch --flake github:lamalex/nix#Tellar`.

### Post-quantum SSH

Hosts use ML-KEM key exchange only and present an `ssh-mldsa44-ed25519`
host key. Logins use the Ed25519 keys in 1Password, because its agent signs
only Ed25519 and RSA today; 1Password targets ML-DSA SSH keys for Q1 2027.
Hosts already trust `ssh-mldsa44-ed25519` user certificates from the user
CA, so switching later means signing the new 1Password keys and emptying
`launi.ssh.userKeys`.

macOS's own `ssh-keygen` is too old; run these inside `nix shell nixpkgs#openssh`.
Create the CAs once, keep the private halves in 1Password or offline, and
commit only the public halves. Until `keys/ssh-host-ca.pub` exists, the Macs
verify hosts by the pinned keys in `known_hosts`.

```sh
ssh-keygen -t mldsa44-ed25519 -C launi-ssh-user-ca -f ~/ssh-ca/user_ca
ssh-keygen -t mldsa44-ed25519 -C launi-ssh-host-ca -f ~/ssh-ca/host_ca
cp ~/ssh-ca/user_ca.pub keys/ssh-user-ca.pub
cp ~/ssh-ca/host_ca.pub keys/ssh-host-ca.pub
```

Sign each host key with the names clients connect with. For a new host,
compare the fingerprint from `ssh-keygen -lf
/etc/ssh/ssh_host_mldsa44_ed25519_key.pub` on its console with the first
connection, then copy the key out and the certificate back:

```sh
ssh-keygen -s ~/ssh-ca/host_ca -h -I tellar -n tellar,TELLAR_IPS -V +52w ssh_host_mldsa44_ed25519_key.pub
sudo install -m 644 ssh_host_mldsa44_ed25519_key-cert.pub /etc/ssh/
sudo systemctl reload sshd
```

Pakled's certificate names `pakled,192.168.18.38,100.121.105.37`. Re-sign
host certificates before they expire.

### Pakled GitHub Actions runner and binary cache

Pakled declares one ephemeral organization runner in the `yaffle-build-farm`
runner group. Before activating it, create that group in the Yaffle GitHub
organization and restrict it to the intended private repositories and workflow
files. Then provision a fine-grained PAT with organization self-hosted runner
read/write permission directly on Pakled:

```sh
sudo install -d -m 0700 /var/lib/github-runner
printf '%s' "$GITHUB_RUNNER_PAT" | sudo tee /var/lib/github-runner/yaffle.token >/dev/null
sudo chmod 0600 /var/lib/github-runner/yaffle.token
```

The token must not contain a trailing newline. It is intentionally absent from
the flake and Nix store.

Attic is colocated on Pakled and exposed only through the Tailscale interface.
Generate its JWT signing secret on Pakled, outside the Nix store:

```sh
sudo install -d -m 0700 /var/lib/atticd-secret
secret="$(openssl genrsa -traditional 4096 | base64 -w0)"
printf 'ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64=%s\n' "$secret" \
  | sudo tee /var/lib/atticd-secret/atticd.env >/dev/null
sudo chmod 0600 /var/lib/atticd-secret/atticd.env
unset secret
```

After applying the configuration, use `atticd-atticadm` on Pakled to create the
cache and separate read/write tokens. Pull-request runners should receive only
read access; cache write tokens belong only in trusted main-branch workflows.

## Adding a new host

Hosts are auto-discovered from `hosts/darwin/` — the directory name becomes the
machine's host name, so there is nothing to register in `flake.nix`.

1. Create `hosts/darwin/<name>/default.nix` that imports a profile:

   ```nix
   {
     imports = [ ../../common/personal.nix ]; # or work.nix
   }
   ```

2. Generate an SSH key for the host as a new SSH Key item in 1Password,
   add the public key to `hostKeys` in `home/alexlauni.nix` (the build fails
   without it), and upload it to GitHub as both an authentication key and a
   signing key.

3. Track it in git (flakes only see tracked files):

   ```sh
   git add hosts/darwin/<name>
   ```

4. Apply it:

   ```sh
   sudo nix run --inputs-from . nix-darwin#darwin-rebuild -- switch --flake path:$PWD#<name>
   ```
