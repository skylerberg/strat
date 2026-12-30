import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const transfers = []
globalThis.OffscreenCanvas = class {
  image = 'blank'
  getContext() {
    return {
      beginPath() {},
      fillRect: () => { this.image = 'rectangle' }
    }
  }
  transferToImageBitmap() {
    transfers.push(this.image)
    this.image = 'blank'
    return { close() {} }
  }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.capture_after_overflow(), true)
assert.equal(transfers.at(-1), 'rectangle')
