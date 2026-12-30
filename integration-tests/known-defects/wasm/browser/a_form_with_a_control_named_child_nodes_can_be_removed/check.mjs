import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  nodeType = 1
  parentNode = null
  children = []
  get childNodes() { return this.children }
}
class Element extends Node {
  ownerDocument = document
  attributes = new Map()
  constructor(tag) {
    super()
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() { this.children = [] }
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.get(name) ?? null }
  setAttribute(name, value) { this.attributes.set(name, value) }
  insertBefore(child) {
    child.parentNode = this
    this.children.push(child)
    const name = child.getAttribute('name')
    if (this.localName === 'form' && name) Object.defineProperty(this, name, { get: () => child })
  }
  remove() {
    const siblings = this.parentNode.children
    siblings.splice(siblings.indexOf(this), 1)
    this.parentNode = null
  }
}
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
globalThis.Node = Node
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(root.childNodes.length, 1)
assert.equal(app.discard(), true)
assert.equal(root.childNodes.length, 0)
