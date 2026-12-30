import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.OffscreenCanvas = class {
  context = null
  constructor(width, height) { Object.assign(this, { width, height }) }
  getContext() { return this.context ??= {} }
  transferToImageBitmap() {
    if (!this.context) throw new DOMException('The canvas has no context', 'InvalidStateError')
    return { close() {} }
  }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.capture(), true)
