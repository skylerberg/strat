import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let configuration
const context = {
  configure(options) {
    if (options.format !== 'rgba8unorm') throw new TypeError('Unknown texture format')
    configuration = options
  },
  unconfigure() { configuration = undefined }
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
  getContext() { return context }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })
const device = { lost: new Promise(() => {}), destroy() {} }
const gpu = { requestAdapter: async () => ({ requestDevice: async () => device }) }
Object.defineProperty(navigator, 'gpu', { value: gpu })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLCanvasElement() })
assert.equal(await app.refuses_an_unknown_format(), true)
assert.equal(configuration?.format, 'rgba8unorm')
