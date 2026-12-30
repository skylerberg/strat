import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  nodeType = 1
  parentNode = null
  childNodes = []
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (this.localName === 'form' && name) Object.defineProperty(this, name, { get: () => child })
  }
}
class Element extends Node {
  ownerDocument = document
  attributes = new Map()
  constructor(tag) {
    super()
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.get(name) ?? null }
  setAttribute(name, value) { this.attributes.set(name, value) }
}
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
Object.assign(globalThis, { Node, Element })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [form] = root.childNodes
assert.equal(app.add_control(), true)
assert.equal(form.childNodes.length, 2)
