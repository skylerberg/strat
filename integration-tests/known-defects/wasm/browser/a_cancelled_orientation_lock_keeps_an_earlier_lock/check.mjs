import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { setImmediate } from 'node:timers/promises'

let locked, finish
let held = false
const orientation = {
  type: 'landscape-primary',
  lock(mode) {
    if (!held) {
      locked = mode
      return Promise.resolve()
    }
    return new Promise(resolve => {
      finish = () => {
        locked = mode
        resolve()
      }
    })
  },
  unlock() { locked = undefined }
}
globalThis.screen = { orientation }

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.lock_landscape(), true)
assert.equal(locked, 'landscape')
held = true
assert.equal(await app.cancel_lock(), true)
held = false
finish()
await setImmediate()
assert.equal(locked, 'landscape')
