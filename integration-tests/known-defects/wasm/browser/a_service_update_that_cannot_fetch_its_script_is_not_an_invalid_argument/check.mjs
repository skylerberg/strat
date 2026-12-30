import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
const registration = {
  async update() { throw new TypeError('An unknown error occurred when fetching the script') }
}
Object.defineProperty(navigator, 'serviceWorker', { value: { register: async () => registration } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { serviceWorkers: { offline: './offline.js' } })
assert.equal(await app.offline_update_is_invalid(), false)
