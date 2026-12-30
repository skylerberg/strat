import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  shadowRoot = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  getRootNode() {
    let node = this
    while (node.parentNode) node = node.parentNode
    return node.nodeType === 11 ? node : document
  }
}
globalThis.document = {
  fullscreenEnabled: true,
  fullscreenElement: null,
  addEventListener() {},
  removeEventListener() {},
  async exitFullscreen() {
    document.fullscreenElement = null
    shadow.fullscreenElement = null
  }
}
globalThis.Element = Element

const host = new Element('my-app')
const root = new Element('main')
const shadow = { nodeType: 11, host, parentNode: null, childNodes: [root], fullscreenElement: null }
host.shadowRoot = shadow
root.parentNode = shadow

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root })
assert.equal(await app.start(), true)
shadow.fullscreenElement = root
document.fullscreenElement = host
assert.equal(await app.leave(), true)
assert.equal(document.fullscreenElement, null)
