import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const scope = new EventTarget()
class DedicatedWorkerGlobalScope {
  static [Symbol.hasInstance](value) { return value === globalThis }
}
for (const [name, value] of Object.entries({
  DedicatedWorkerGlobalScope,
  self: globalThis,
  addEventListener: scope.addEventListener.bind(scope),
  removeEventListener: scope.removeEventListener.bind(scope),
  postMessage() {}
})) Object.defineProperty(globalThis, name, { value, configurable: true, writable: true })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
scope.addEventListener('error', event => event.preventDefault())
const app = await instantiate(readFileSync(program))
const parent = app.Parent.open()
const error = new Event('error', { cancelable: true })
scope.dispatchEvent(error)
assert.equal(error.defaultPrevented, true)
scope.dispatchEvent(new MessageEvent('message', { data: Uint8Array.of(7) }))
assert.equal(parent.receives_seven(), true)
