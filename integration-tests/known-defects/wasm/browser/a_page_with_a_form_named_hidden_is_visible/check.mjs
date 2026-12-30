import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Document {
  get hidden() { return false }
  get visibilityState() { return 'visible' }
  hasFocus() { return true }
  createElement(tag) { return new Element(tag) }
  createAttribute() {}
}
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = new Map()
  constructor(tag) { this.localName = tag }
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
    if (child.localName === 'form' && name) Object.defineProperty(document, name, { get: () => child })
  }
}
globalThis.document = new Document()
globalThis.devicePixelRatio = 1
Object.assign(globalThis, { Document, Element })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.is_visible(), true)
assert.equal(app.start(), true)
assert.equal(app.is_visible(), true)
