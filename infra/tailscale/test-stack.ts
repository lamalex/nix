import * as TS from '@distilled.cloud/tailscale';
import { Redacted } from 'effect';
import { policyStack } from './policy';
import { dnsStack } from './dns';

const port = Number(process.env.TEST_API_PORT);
if (!port) throw new Error('Missing test server');
const stack = process.env.TEST_DNS === '1' ? dnsStack : policyStack;
export default stack(write => TS.fromApiKey({
  apiBaseUrl: `http://127.0.0.1:${port}/api/v2`,
  apiKey: Redacted.make(write ? 'writer' : 'reader'),
}));
