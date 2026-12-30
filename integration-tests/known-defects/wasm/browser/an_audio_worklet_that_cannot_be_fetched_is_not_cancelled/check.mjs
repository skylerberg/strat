import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
let attempts = 0
globalThis.AudioContext = class {
  state = 'running'
  audioWorklet = {
    async addModule() {
      attempts++
      throw new DOMException("Unable to load a worklet's module.", 'AbortError')
    }
  }
  async close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { audioWorklets: { tone: './tone.js' } })
const cancelled = await app.loading_is_cancelled()
assert.equal(attempts, 1)
assert.equal(cancelled, false)
