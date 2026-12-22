// People using the app: open sockets, screens being opened, and SOS events (bin/sizetest app).
import http from 'k6/http'
import { check, sleep } from 'k6'
import exec from 'k6/execution'
import { SharedArray } from 'k6/data'
import { WebSocket } from 'k6/websockets'

const N = (k, d) => Number(__ENV[k] || d)
const PEOPLE = N('PEOPLE', 500), SECS = N('SECS', 60), SOS = N('SOS_PER_MIN', 6)
const API = `https://${__ENV.BOX}/api/v1`
const users = new SharedArray('users', () => JSON.parse(open('/data/tokens.json')))
const PER_VU = 50
const sockets = Math.ceil(PEOPLE / PER_VU)

export const options = {
  insecureSkipTLSVerify: true,
  summaryTrendStats: ['med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    online: { executor: 'per-vu-iterations', vus: sockets, iterations: 1, maxDuration: `${SECS + 60}s`, exec: 'online' },
    // Somebody with the app open asks the server for something about every 10 seconds.
    screens: { executor: 'constant-arrival-rate', rate: Math.ceil(PEOPLE / 10), timeUnit: '1s', duration: `${SECS}s`,
      startTime: '15s', preAllocatedVUs: Math.min(1500, Math.ceil(PEOPLE / 5) + 20), exec: 'screens' },
    sos: { executor: 'constant-arrival-rate', rate: SOS, timeUnit: '60s', duration: `${SECS - 20}s`, startTime: '15s',
      preAllocatedVUs: 10 + SOS, exec: 'sos' },
  },
  thresholds: { 'http_req_duration{kind:screen}': ['p(95)<500'], 'http_req_duration{kind:sos}': ['p(95)<500'],
    'http_req_duration{kind:search}': ['p(95)<500'], http_req_failed: ['rate<0.01'], dropped_iterations: ['count<1'], joined: ['rate>0.99'],
    ...Object.fromEntries(['/posts/feed', '/me', '/shops/nearby', '/volunteers/nearby', '/news'].map((s) => [`http_req_duration{screen:${s}}`, ['p(95)<500']])) },
}
import { Rate } from 'k6/metrics'
const joined = new Rate('joined')

const cities = [[28.6139, 77.209], [19.076, 72.8777], [12.9716, 77.5946], [26.9124, 75.7873], [23.0225, 72.5714]]
const near = () => { const c = cities[Math.floor(Math.random() * 5)]; return [c[0] + (Math.random() - .5) * .1, c[1] + (Math.random() - .5) * .1] }
const pick = (a) => a[Math.floor(Math.random() * a.length)]
const head = (u, more) => ({ Authorization: `Bearer ${u[1]}`, 'Content-Type': 'application/json', ...more })

export function online() {
  const first = exec.scenario.iterationInTest * PER_VU
  for (let i = 0; i < PER_VU && first + i < PEOPLE; i++) {
    const [id, token] = users[(first + i) % users.length]
    setTimeout(() => {
      const ws = new WebSocket(`wss://${__ENV.BOX}/socket/websocket?vsn=2.0.0&token=${token}`)
      let ok = false, beat
      ws.onopen = () => {
        ws.send(JSON.stringify(['1', '1', `user:${id}`, 'phx_join', {}]))
        beat = setInterval(() => ws.send(JSON.stringify([null, '2', 'phoenix', 'heartbeat', {}])), 30000)
      }
      ws.onmessage = (m) => { if (!ok && String(m.data).includes('"ok"')) { ok = true; joined.add(true) } }
      ws.onerror = () => { if (!ok) joined.add(false) }
      setTimeout(() => { clearInterval(beat); ws.close() }, SECS * 1000 + 10000)
    }, Math.random() * 12000)
  }
}

export function screens() {
  const u = pick(users), [lat, lng] = near(), h = { headers: head(u) }
  const get = (path, kind = 'screen') => check(http.get(API + path, { ...h, tags: { kind, screen: path.split('?')[0].replace(/\d+/, 'ID') } }), { 'answered': (r) => r.status < 400 })
  const r = Math.random()
  if (r < .30) get(`/posts/feed?lat=${lat}&lng=${lng}`)
  else if (r < .45) get('/me/sos-alerts/unread-count')
  else if (r < .55) get('/me')
  else if (r < .62) get('/me/contacts')
  else if (r < .72) get(`/shops/nearby?lat=${lat}&lng=${lng}`)
  else if (r < .80) get(`/volunteers/nearby?lat=${lat}&lng=${lng}&radius_m=1000`)
  else if (r < .85) get('/me/sos-alerts?status=past')
  else if (r < .90) get(`/search/nearby?q=${encodeURIComponent(pick(['atta', 'doodh', 'mobile charger', 'plumber', 'rice', 'dawai']))}&lat=${lat}&lng=${lng}`, 'search')
  else if (r < .95) get('/news')
  else get('/me/sos-alerts?status=open')
}

// Raise, alert volunteers around, send the location every 5 s, and end it.
export function sos() {
  const u = pick(users), [lat, lng] = near(), t = { tags: { kind: 'sos', screen: 'sos' } }
  const post = (p, b, more) => http.post(API + p, JSON.stringify(b), { headers: head(u, more), ...t })
  const r = post('/sos-events', { lat, lng, trigger_source: 'app_button', countdown_s: 0, contacts_only: false }, { 'Idempotency-Key': `size-${__VU}-${__ITER}-${Date.now()}` })
  if (!check(r, { 'SOS raised': (x) => x.status === 201 })) return console.log(r.status, String(r.body).slice(0, 300))
  const id = r.json('sos_event.id')
  check(post(`/sos-events/${id}/escalate`, {}), { 'volunteers alerted': (x) => x.status === 200 })
  for (let i = 0; i < 3; i++) { sleep(5); check(post(`/sos-events/${id}/locations`, { lat, lng, accuracy_m: 10 }), { 'location sent': (x) => x.status < 300 }) }
  post(`/sos-events/${id}/cancel`, {})
}
