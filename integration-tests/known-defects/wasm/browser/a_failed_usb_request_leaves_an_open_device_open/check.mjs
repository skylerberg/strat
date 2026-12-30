import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const device = {
  opened: false,
  async open() { this.opened = true },
  async close() { this.opened = false },
  async selectConfiguration() {},
  async claimInterface() { throw new DOMException('No such interface', 'NotFoundError') }
}
const usb = { getDevices: async () => [device], requestDevice: async () => device }
Object.defineProperty(navigator, 'usb', { value: usb })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.request_missing_interface(), false)
assert.equal(device.opened, true)
