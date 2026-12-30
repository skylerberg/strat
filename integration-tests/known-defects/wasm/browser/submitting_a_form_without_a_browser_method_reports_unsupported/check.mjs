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
}
globalThis.document = {
  baseURI: 'https://app.test/',
  createElement: tag => new HTMLFormElement(tag)
}
Object.defineProperty(globalThis, 'location', { configurable: true, value: new URL('https://app.test/') })
Object.assign(globalThis, { Element, HTMLElement, HTMLFormElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLElement('main') })
assert.equal(app.start(), true)
assert.equal(app.submitting_is_unsupported(), true)
