// Used by the browser tests of the app and the admin (Playwright, real test server): every API
// answer the page gets, and every field it sends, must be in priv/openapi.json.
// CONTRACT=record only records. Answers are also recorded in _build/openapi/ for `MIX_ENV=test bin/mix sos.openapi`.
import { appendFileSync, mkdirSync, readFileSync } from 'node:fs'

const root = new URL('../../', import.meta.url)
const spec = JSON.parse(readFileSync(new URL('priv/openapi.json', root), 'utf8'))
const record = new URL('_build/openapi/', root)
mkdirSync(record, { recursive: true })

const routes = Object.keys(spec.paths)
  .map((path) => ({ path, re: new RegExp(`^${path.replace(/\{\w+\}/g, '[^/]+')}$`) }))
  // Fixed words before {id}: /posts/feed is not /posts/{id}.
  .sort((a, b) => a.path.split('{').length - b.path.split('{').length)

const deref = (s) => (s?.$ref ? spec.components.schemas[s.$ref.split('/').pop()] : s)
const typeOf = (v) =>
  v === null ? 'null' : Array.isArray(v) ? 'array' : Number.isInteger(v) ? 'integer' : typeof v

function errors(schema, v, at) {
  const s = deref(schema)
  if (!s) return []
  if (s.anyOf) {
    const all = s.anyOf.map((o) => errors(o, v, at))
    return all.some((e) => !e.length) ? [] : all.sort((a, b) => b.length - a.length)[0]
  }
  const type = typeOf(v)
  const types = [s.type ?? []].flat()
  if (types.length && !types.includes(type) && !(type === 'integer' && types.includes('number')))
    return [`${at}: expected ${types.join(' or ')}, got ${type}`]
  if (type === 'array') return s.items ? v.flatMap((x) => errors(s.items, x, `${at}[]`)) : []
  if (type !== 'object') return []
  const missing = (s.required ?? []).filter((k) => !(k in v)).map((k) => `${at}.${k}: missing`)
  return missing.concat(
    Object.entries(v).flatMap(([k, x]) => {
      if (s.properties?.[k]) return errors(s.properties[k], x, `${at}.${k}`)
      if (s.additionalProperties) return errors(s.additionalProperties, x, `${at}.*`)
      return s.properties ? [`${at}.${k}: not in the file`] : []
    }),
  )
}

function check(e) {
  const where = `${e.method.toUpperCase()} ${e.path} ${e.status}`
  const op = spec.paths[e.path]?.[e.method]
  if (!op) return [`${where}: not in the file`]
  const failed = e.status >= '400'
  const response = op.responses[e.status] ?? (failed && op.responses.default)
  if (!response) return [`${where}: this status is not in the file`]
  const schema = Object.values(response.content ?? {})[0]?.schema
  const found = schema && e.body !== undefined ? errors(schema, e.body, '') : []
  if (!failed) {
    const sent = op.requestBody?.content['application/json'].schema
    if (e.request) found.push(...errors(sent ?? { properties: {} }, e.request, ' sent'))
    const known = (op.parameters ?? []).map((p) => p.name)
    found.push(...e.query.filter((q) => !known.includes(q)).map((q) => ` sent ?${q}: not in the file`))
  }
  return [...new Set(found)].map((p) => `${where} ${p}`)
}

/** Watches [page]; the returned function gives the problems found since it was last called. */
export function watchApi(page) {
  let problems = []
  let reading = []
  page.on('response', (r) => {
    const url = new URL(r.url())
    if (!/^\/api\/v1\/(?!dev\/)/.test(url.pathname) || r.status() === 304) return
    if (r.request().method() === 'OPTIONS') return
    const read = async () => {
      const type = r.headers()['content-type'] ?? ''
      let body
      // A page that has moved on takes the answer with it.
      if (type.includes('json')) body = await r.json().catch(() => undefined)
      if (type.includes('json') && body === undefined) return
      let request = null
      try {
        request = r.request().postDataJSON()
      } catch {}
      const path = routes.find(({ re }) => re.test(url.pathname))?.path ?? url.pathname
      const e = {
        method: r.request().method().toLowerCase(),
        path,
        status: String(r.status()),
        query: [...new Set(url.searchParams.keys())],
        request,
        body: body ?? null,
      }
      appendFileSync(new URL('browser.ndjson', record), JSON.stringify(e) + '\n')
      if (e.body === null) e.body = type.includes('json') ? null : undefined
      problems.push(...check(e))
    }
    reading.push(read().catch((err) => problems.push(`contract check crashed: ${err}`)))
  })
  return async () => {
    await Promise.all(reading)
    const found = process.env.CONTRACT === 'record' ? [] : [...new Set(problems)]
    problems = []
    reading = []
    return found
  }
}
