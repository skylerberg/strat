import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let attempts = 0
const writer = {
  async close() {
    attempts++
    throw new DOMException('Blocked by Safe Browsing.', 'AbortError')
  },
  async abort() {}
}
globalThis.showSaveFilePicker = async () => ({ createWritable: async () => writer })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const cancelled = await app.finishing_is_cancelled()
assert.equal(attempts, 1)
assert.equal(cancelled, false)
