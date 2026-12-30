import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
const draining = new Promise(() => {})
let isWaiting = false
let closeSession
globalThis.WebTransport = class {
  ready = Promise.resolve()
  closed = new Promise(resolve => { closeSession = resolve })
  get draining() {
    isWaiting = true
    return draining
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const waiting = app.wait_for_drain()
while (!isWaiting) await turn()
closeSession({ closeCode: 0, reason: '' })
const timeout = turn().then(turn).then(() => 'suspended')
assert.notEqual(await Promise.race([waiting, timeout]), 'suspended')
