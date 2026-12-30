import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
const device = Object.assign(new EventTarget(), {
  opened: false,
  async open() { this.opened = true },
  async close() { this.opened = false }
})
const hid = Object.assign(new EventTarget(), { requestDevice: async () => [device] })
Object.defineProperty(navigator, 'hid', { value: hid })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const waiting = app.waiting_fails()
while (!device.opened) await turn()
await turn()
device.opened = false
hid.dispatchEvent(Object.assign(new Event('disconnect'), { device }))
const timeout = new Promise(resolve => setTimeout(resolve, 1000, 'still waiting'))
assert.equal(await Promise.race([waiting, timeout]), true)
