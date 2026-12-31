import hashlib
import io
import json
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from tailnet import reconcile


class PolicyTest(unittest.TestCase):
    def setUp(self):
        self.config = json.loads(Path('policy.json').read_text())
        self.devices = [
            dict(name=name + '.example.ts.net', nodeId=str(i), authorized=True,
                 isExternal=False, user=self.config['owner'],
                 addresses=[f'fd00::{i}', f'100.64.0.{i}'])
            for i, name in enumerate(self.config['destinations'], 1)
        ]
        self.live = {'grants': [{'src': ['*'], 'dst': ['*'], 'ip': ['*']}]}
        self.etag = '"original"'
        self.validation = {}

    def api(self, path, data=None, **headers):
        if path == 'devices?fields=all':
            return {'devices': self.devices}, None
        if path == 'acl/validate':
            return self.validation, None
        self.assertEqual(path, 'acl')
        if data is not None:
            self.assertEqual(headers['If-Match'], self.etag)
            self.live = json.loads(data)
        return self.live, self.etag

    def run_policy(self, plan=None):
        with redirect_stdout(io.StringIO()) as output:
            reconcile(self.config, self.api, plan)
        return output.getvalue()

    def test_plan_and_apply(self):
        original = self.live
        plan = self.run_policy().split('Plan ID: ')[1].strip()
        self.assertIs(self.live, original)
        self.run_policy(plan)
        self.assertEqual(self.live['hosts']['pakled'], '100.64.0.1')
        self.assertEqual(self.live['hosts']['pakled-v6'], 'fd00::1')
        self.assertIn('in sync', self.run_policy())

    def test_refuse_unreviewed_changes(self):
        original = self.live
        plan = self.run_policy().split('Plan ID: ')[1].strip()
        self.etag = '"changed"'
        with self.assertRaisesRegex(ValueError, 'Stale plan'):
            self.run_policy(plan)
        self.etag = '"original"'
        self.devices[0]['addresses'][1] = '100.64.0.9'
        with self.assertRaisesRegex(ValueError, 'Stale plan'):
            self.run_policy(plan)
        self.assertIs(self.live, original)

    def test_recheck_before_writing(self):
        original = self.live
        plan = self.run_policy().split('Plan ID: ')[1].strip()
        self.validation = {'message': 'test(s) failed'}
        with self.assertRaisesRegex(ValueError, 'validation failed'):
            self.run_policy(plan)
        self.validation = {}
        self.config['retired'] = [hashlib.sha256(b'old').hexdigest()]
        self.devices.append(dict(name='renamed.example.ts.net', nodeId='old'))
        with self.assertRaisesRegex(ValueError, 'Rollout blocked'):
            self.run_policy(plan)
        self.assertIs(self.live, original)
