import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
globalThis.CSS = { supports: () => true }
let keyframes
class Element {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  animate(frames) {
    keyframes = frames
    return { cancel() {} }
  }
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element() })
assert.equal(app.start(), true)
assert.equal(app.animate(), true)
assert.equal(keyframes[0].offset, 0)
assert.equal(keyframes[0].cssFloat, 'left')
assert.equal(keyframes[0].cssOffset, 'none')
