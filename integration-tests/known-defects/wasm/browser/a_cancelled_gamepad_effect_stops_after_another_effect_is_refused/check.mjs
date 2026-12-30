import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let preempt
let resets = 0
const vibrationActuator = {
  effects: ['dual-rumble'],
  playEffect(effect, { duration }) {
    if (duration > 5000) return Promise.reject(new TypeError('Invalid effect'))
    return new Promise(resolve => { preempt = () => resolve('preempted') })
  },
  async reset() {
    resets++
    preempt?.()
    return 'complete'
  }
}
const pad = { connected: true, index: 0, vibrationActuator }
Object.defineProperty(navigator, 'getGamepads', { value: () => [pad] })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.cancel_playback(), true)
assert.equal(typeof preempt, 'function')
assert.equal(resets, 1)
