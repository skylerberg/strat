import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  parentNode = null
  childNodes = []
  get nodeType() { return 1 }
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
  getBoundingClientRect() { return { x: 0, y: 0, width: 10, height: 10 } }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (this.localName === 'form' && name) Object.defineProperty(this, name, { get: () => child })
  }
}
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
globalThis.Node = Node
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(app.measures_the_form(), true)
