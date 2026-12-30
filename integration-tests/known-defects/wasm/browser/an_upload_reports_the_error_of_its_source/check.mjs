import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('http://localhost/')
let uploads = 0
globalThis.fetch = async request => {
  if (request.method === 'GET') return new Response(new Uint8Array(8))
  uploads++
  try { await request.arrayBuffer() }
  catch { throw new TypeError('Failed to fetch') }
  return new Response()
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const result = await app.relay_is_too_large()
assert.equal(uploads, 1)
assert.equal(result, true)
