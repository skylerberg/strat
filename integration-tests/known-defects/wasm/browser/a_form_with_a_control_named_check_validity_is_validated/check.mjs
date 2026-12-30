import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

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
  }
}
class HTMLElement extends Element {}
class HTMLFormElement extends HTMLElement {
  get elements() { return this.childNodes }
  checkValidity() { return true }
  reportValidity() { return true }
  insertBefore(child) {
    super.insertBefore(child)
    const name = child.getAttribute('name')
    if (name) Object.defineProperty(this, name, { get: () => child })
  }
}
class HTMLInputElement extends HTMLElement {
  checkValidity() { return true }
  reportValidity() { return true }
}
globalThis.document = {
  createElement: tag => tag === 'form' ? new HTMLFormElement(tag) : new HTMLInputElement(tag),
  createAttribute() {}
}
Object.assign(globalThis, { Element, HTMLElement, HTMLFormElement, HTMLInputElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLElement('main') })
assert.equal(app.start(), true)
assert.equal(app.is_valid(), true)
