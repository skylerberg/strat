import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
globalThis.Notification = { permission: 'denied', requestPermission: async () => 'denied' }
const registration = {
  async showNotification() { throw new TypeError('No notification permission has been granted') }
}
Object.defineProperty(navigator, 'serviceWorker', { value: { register: async () => registration } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { serviceWorkers: { offline: './offline.js' } })
assert.equal(await app.notify_without_permission(), true)
