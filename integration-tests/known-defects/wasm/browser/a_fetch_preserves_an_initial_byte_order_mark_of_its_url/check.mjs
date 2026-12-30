import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let requested
globalThis.location = new URL('http://localhost/')
globalThis.fetch = async request => {
  requested = new URL(request.url)
  return new Response('')
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.fetches('data'), true)
assert.equal(requested.pathname, '/data')
assert.equal(await app.fetches('\uFEFFdata'), true)
assert.equal(requested.pathname, '/%EF%BB%BFdata')
