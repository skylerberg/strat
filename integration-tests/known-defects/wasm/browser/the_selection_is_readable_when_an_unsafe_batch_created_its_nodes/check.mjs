import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let selected = null
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  addEventListener() {}
  removeEventListener() {}
  replaceChildren() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
globalThis.document = {
  createElement: tag => new Element(tag),
  getSelection: () => ({ anchorNode: selected, anchorOffset: 0, focusNode: selected, focusOffset: 0 })
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(app.reads_the_selection(), true)
selected = root.childNodes[0]
assert.equal(app.reads_the_selection(), true)
