import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
let attempts = 0
const registration = {
  pushManager: {
    async subscribe() {
      attempts++
      throw new DOMException('Registration failed - push service error', 'AbortError')
    }
  }
}
Object.defineProperty(navigator, 'serviceWorker', { value: { register: async () => registration } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { serviceWorkers: { offline: './offline.js' } })
assert.equal(await app.subscription_is_cancelled(), false)
assert.equal(attempts, 1)
