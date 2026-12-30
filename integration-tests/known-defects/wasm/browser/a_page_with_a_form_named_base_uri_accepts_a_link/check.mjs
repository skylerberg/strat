import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  get baseURI() { return 'https://app.example/' }
}
class Document extends Node {
  createElement(tag) { return new Element(tag) }
  createAttribute() {}
}
class Element extends Node {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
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
  getAttributeNS(namespace, name) { return this.getAttribute(name) }
  setAttribute(name, value) { this.attributes.set(name, value) }
  setAttributeNS(namespace, name, value) { this.setAttribute(name, value) }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (child.localName === 'form' && name) Object.defineProperty(document, name, { get: () => child })
  }
}
globalThis.location = new URL('https://app.example/')
globalThis.document = new Document()
Object.assign(globalThis, { Node, Document, Element })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(app.add_link(), true)
assert.equal(root.childNodes[1].getAttribute('href'), 'https://app.example/help')
