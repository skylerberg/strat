import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  nodeType = 1
  parentNode = null
  childNodes = []
  get textContent() { return 'Find' }
}
class Element extends Node {
  ownerDocument = document
  attributes = new Map()
  constructor(tag) {
    super()
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.get(name) ?? null }
  setAttribute(name, value) { this.attributes.set(name, value) }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (this.localName === 'form' && name) Object.defineProperty(this, name, { get: () => child })
  }
}
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
Object.assign(globalThis, { Node, Element })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(app.has_text(), true)
