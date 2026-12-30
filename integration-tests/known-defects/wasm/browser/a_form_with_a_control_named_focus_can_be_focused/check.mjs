import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let focused
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = new Map()
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() { this.childNodes = [] }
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
class HTMLElement extends Element {
  focus() { focused = this }
}
globalThis.document = { createElement: tag => new HTMLElement(tag), createAttribute() {} }
Object.assign(globalThis, { Element, HTMLElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new HTMLElement('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(app.focus_form(), true)
assert.equal(focused, root.childNodes[0])
