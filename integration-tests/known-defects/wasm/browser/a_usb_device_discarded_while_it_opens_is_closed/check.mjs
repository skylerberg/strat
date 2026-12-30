import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
let finishOpening
const device = {
  opened: false,
  async open() {
    await new Promise(resolve => { finishOpening = resolve })
    this.opened = true
  },
  async close() { this.opened = false }
}
Object.defineProperty(navigator, 'usb', { value: { getDevices: async () => [device] } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const opening = app.open()
while (!finishOpening) await turn()
assert.equal(await app.discard(), true)
finishOpening()
assert.equal(await opening, false)
await turn()
assert.equal(device.opened, false)
