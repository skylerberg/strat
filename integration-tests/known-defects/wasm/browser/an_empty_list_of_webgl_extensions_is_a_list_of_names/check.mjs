import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
const gl = {
  NO_ERROR: 0,
  isContextLost: () => false,
  getSupportedExtensions: () => [],
  getError: () => 0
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
assert.equal(app.has_no_extensions(), true)
