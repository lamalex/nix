"""Plan by default. Only an explicit, matching plan may replace the policy."""

import argparse
import difflib
import hashlib
import ipaddress
import json
import os
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def render(config, devices):
    hosts = {}
    blocked = []
    for device in devices:
        name = device['name'].split('.')[0]
        fingerprint = hashlib.sha256(device['nodeId'].encode()).hexdigest()
        if fingerprint in config['retired'] and device.get('tags') != ['tag:retired']:
            blocked.append(name)
        if name not in config['destinations']:
            continue
        if (not device['authorized'] or device['isExternal'] or device.get('tags')
                or device['user'] != config['owner']):
            raise ValueError(f'Unexpected ownership or authorization for {name}')
        for address in device['addresses']:
            alias = name if ipaddress.ip_address(address).version == 4 else name + '-v6'
            if alias in hosts:
                raise ValueError(f'Ambiguous address for {alias}')
            hosts[alias] = address
    for name in config['destinations']:
        if name not in hosts or name + '-v6' not in hosts:
            raise ValueError(f'Missing destination or address for {name}')
    return dict(config['policy'], hosts=hosts), blocked


def request(path, data=None, **headers):
    req = Request('https://api.tailscale.com/api/v2/' + path, data)
    for key, value in headers.items():
        req.add_unredirected_header(key, value)
    with urlopen(req, timeout=30) as response:
        return json.load(response), response.headers.get('ETag')


def reconcile(config, api, apply=None):
    live, etag = api('acl')
    inventory, _ = api('devices?fields=all')
    candidate, blocked = render(config, inventory['devices'])
    body = json.dumps(candidate, sort_keys=True, indent=2).encode()
    result, _ = api('acl/validate', body)
    # Tailscale also returns HTTP 200 for failed policy assertions.
    if result != {}:
        raise ValueError(f'Policy validation failed: {result}')
    print('Tailscale validated the candidate.')
    if live != candidate:
        before = json.dumps(live, sort_keys=True, indent=2).splitlines()
        print('\n'.join(difflib.unified_diff(before, body.decode().splitlines(),
                                             'live', 'candidate', lineterm='')))
    if blocked:
        raise ValueError('Rollout blocked: retire or isolate ' + ', '.join(sorted(blocked)))
    if live == candidate:
        print('Policy is in sync.')
        return
    if not etag or not (etag.startswith('"') and etag.endswith('"')):
        raise ValueError('Missing a specific policy ETag')
    plan = hashlib.sha256(config['tailnet'].encode() + etag.encode() + body).hexdigest()
    if apply is None:
        print('Plan ID:', plan)
        return
    if apply != plan:
        raise ValueError('Stale plan: review a fresh diff')
    api('acl', body, **{'If-Match': etag})
    saved, _ = api('acl')
    if saved != candidate:
        raise ValueError('Policy write returned but read-back differs; inspect before retrying')
    print('Policy applied and verified.')


def main():
    parser = argparse.ArgumentParser(prog='tailnet', description=__doc__, allow_abbrev=False)
    parser.add_argument('config', type=Path, help=argparse.SUPPRESS)
    parser.add_argument('--apply', metavar='PLAN_ID')
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    key = ('TAILSCALE_POLICY_OAUTH_ID_AND_SECRET' if args.apply is None
           else 'TAILSCALE_POLICY_WRITE_OAUTH_ID_AND_SECRET')
    client, _, secret = os.getenv(key, '').partition(':')
    if not client.strip() or not secret.strip():
        raise ValueError(f'Set {key} to client-ID:client-secret')
    form = urlencode(dict(client_id=client.strip(), client_secret=secret.strip(),
                          grant_type='client_credentials'))
    token, _ = request('oauth/token', form.encode())
    scopes = {'devices:core:read', 'devices:posture_attributes', 'policy_file'}
    if args.apply is None:
        scopes = {'devices:core:read', 'devices:posture_attributes:read', 'policy_file:read'}
    if set(token.get('scope', '').split()) != scopes:
        raise ValueError(f'Expected OAuth scopes: {sorted(scopes)}')

    def api(path, data=None, **headers):
        return request(f"tailnet/{config['tailnet']}/{path}", data, **{
            'Authorization': 'Bearer ' + token['access_token'],
            'Accept': 'application/json', 'Content-Type': 'application/json', **headers,
        })

    reconcile(config, api, args.apply)


if __name__ == '__main__':
    try:
        main()
    except (HTTPError, URLError, ValueError, TimeoutError) as error:
        raise SystemExit(str(error))
