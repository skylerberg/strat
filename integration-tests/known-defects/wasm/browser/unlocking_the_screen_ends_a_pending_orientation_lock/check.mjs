import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
let locked = false
let pending
const orientation = {
  type: 'landscape-primary',
  lock: () => new Promise((resolve, reject) => { pending = { resolve, reject } }),
  unlock() {
    locked = false
    pending?.reject(new DOMException('The lock was replaced', 'AbortError'))
    pending = undefined
  }
}
function finishLocking() {
  if (!pending) return
  locked = true
  pending.resolve()
  pending = undefined
}
globalThis.screen = { orientation }

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const locking = app.lock_landscape()
while (!pending) await turn()
assert.equal(await app.unlock(), true)
finishLocking()
await locking
assert.equal(locked, false)
