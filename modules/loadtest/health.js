import http from 'k6/http';
import { check } from 'k6';

const baseUrl = (__ENV.BASE_URL || '').replace(/\/+$/, '');
if (!/^https?:\/\/[a-zA-Z0-9.-]+(:\d+)?$/.test(baseUrl)) {
  throw new Error('Set BASE_URL to the test origin without a path');
}

export const options = {
  vus: 1,
  iterations: 1,
  thresholds: { checks: ['rate==1'], http_req_failed: ['rate==0'] },
};

export default function () {
  const response = http.get(`${baseUrl}/healthz`, { redirects: 0, timeout: '10s' });
  check(response, { 'healthz returns HTTP 200': (res) => res.status === 200 });
}
