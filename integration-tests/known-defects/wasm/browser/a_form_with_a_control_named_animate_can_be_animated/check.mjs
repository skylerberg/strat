import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let animated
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
  animate() {
    animated = this
    return { cancel() {} }
  }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (this.localName === 'form' && name) Object.defineProperty(this, name, { get: () => child })
  }
}
globalThis.CSS = { supports: () => true }
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(app.fade(), true)
assert.equal(animated, root.childNodes[0])
