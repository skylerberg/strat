import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
const gl = {
  NO_ERROR: 0,
  isContextLost: () => false,
  createProgram: () => ({ shaders: [] }),
  createShader: () => ({}),
  attachShader(program, shader) { program.shaders.push(shader) },
  detachShader(program, shader) { program.shaders.splice(program.shaders.indexOf(shader), 1) },
  deleteShader() {},
  getAttachedShaders: program => [...program.shaders],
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
assert.equal(app.attach_and_delete(), true)
assert.equal(app.lists_shaders(), true)
