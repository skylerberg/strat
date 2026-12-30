import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const characteristic = {
  async readValue() {
    if (!gatt.connected) throw new DOMException('GATT Server is disconnected', 'NetworkError')
    return new DataView(Uint8Array.of(7).buffer)
  }
}
const gatt = {
  connected: false,
  async connect() {
    this.connected = true
    return this
  },
  disconnect() { this.connected = false },
  getPrimaryService: async () => ({ getCharacteristic: async () => characteristic })
}
const device = Object.assign(new EventTarget(), { gatt })
Object.defineProperty(navigator, 'bluetooth', { value: { requestDevice: async () => device } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.read_after_closing_another(), true)
