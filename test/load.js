// Sends a steady number of requests per second, whatever the response time.
import http from 'k6/http';

export const options = {
  discardResponseBodies: true,
  // New visitors open new connections. Without this, the load would stick to the old pods
  // and the new version would never be tested.
  noConnectionReuse: true,
  scenarios: {
    load: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE),
      duration: __ENV.DURATION,
      preAllocatedVUs: 50,
      maxVUs: 200,
    },
  },
  thresholds: { http_req_failed: [`rate<=${__ENV.MAX_FAILED}`], http_reqs: ['count>100'] },
};

export default () => http.get(`http://demo.demo/?ms=${__ENV.WORK_MS}`);

export function handleSummary(data) {
  const m = data.metrics, failed = m.http_req_failed.values.passes || 0;
  return { stdout: `RESULT requests=${m.http_reqs.values.count} failed=${failed}\n` };
}
