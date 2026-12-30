import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const gatt = {
  connected: false,
  async connect() {
    this.connected = true
    return this
  },
  disconnect() { this.connected = false },
  async getPrimaryService(service) {
    if (service !== 'battery_service') throw new DOMException('No such service', 'NotFoundError')
    return { getCharacteristic: async () => ({}) }
  }
}
const device = Object.assign(new EventTarget(), { gatt })
Object.defineProperty(navigator, 'bluetooth', { value: { requestDevice: async () => device } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.request_missing_service(), false)
assert.equal(gatt.connected, true)
