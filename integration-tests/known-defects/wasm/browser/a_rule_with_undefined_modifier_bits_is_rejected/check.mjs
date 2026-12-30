import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() { this.childNodes = [] }
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode?.childNodes.splice(child.parentNode.childNodes.indexOf(child), 1)
    child.parentNode = this
    this.childNodes.push(child)
  }
  remove() {
    const siblings = this.parentNode.childNodes
    siblings.splice(siblings.indexOf(this), 1)
    this.parentNode = null
  }
}
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.deepEqual(root.childNodes.map(node => node.localName), ['div', 'p'])
assert.equal(app.rejects_undefined_modifier_bits(), true)
assert.deepEqual(root.childNodes.map(node => node.localName), ['div', 'p'])
