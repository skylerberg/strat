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
  insertBefore(child) {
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
const [removed] = root.childNodes
assert.equal(app.replace(), true)
assert.equal(root.childNodes.length, 1)
assert.notEqual(root.childNodes[0], removed)
