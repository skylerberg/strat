import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  async requestFullscreen() { throw new TypeError('Permissions check failed') }
}
globalThis.document = {
  fullscreenEnabled: true,
  fullscreenElement: null,
  addEventListener() {},
  removeEventListener() {}
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(await app.start(), true)
assert.equal(await app.is_denied(), true)
