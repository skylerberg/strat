import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
const origins = []
const gl = {
  NO_ERROR: 0,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => false,
  viewport(x) {
    const [signed] = Int32Array.of(x)
    origins.push(signed)
  },
  getError: () => gl.NO_ERROR
}
class Element {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
}
class HTMLCanvasElement extends Element {
  getContext() { return gl }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLCanvasElement() })
assert.equal(app.start(), true)
assert.equal(app.place(10), true)
assert.deepEqual(origins, [10])
assert.equal(app.place(4294967295), false)
assert.deepEqual(origins, [10])
