import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
let attempts = 0
const serviceWorker = {
  async register() {
    attempts++
    throw new TypeError('An unknown error occurred when fetching the script')
  }
}
Object.defineProperty(navigator, 'serviceWorker', { value: serviceWorker })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { serviceWorkers: { offline: './offline.js' } })
const invalid = await app.offline_registration_is_invalid()
assert.equal(attempts, 1)
assert.equal(invalid, false)
