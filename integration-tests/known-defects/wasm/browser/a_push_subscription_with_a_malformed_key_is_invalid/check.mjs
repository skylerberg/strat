import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
const pushManager = {
  async subscribe({ applicationServerKey }) {
    if (applicationServerKey.length !== 65 || applicationServerKey[0] !== 4) {
      throw new DOMException('The key is not a point on the P-256 curve', 'InvalidAccessError')
    }
    return { endpoint: 'https://push.example.com/1' }
  }
}
Object.defineProperty(navigator, 'serviceWorker', { value: { register: async () => ({ pushManager }) } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { serviceWorkers: { offline: './offline.js' } })
assert.equal(await app.malformed_key_is_invalid(), true)
