import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('http://localhost/')
globalThis.fetch = async () => Object.defineProperty(new Response('denied'), 'status', { value: 999 })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.fetched_status(), 999)
