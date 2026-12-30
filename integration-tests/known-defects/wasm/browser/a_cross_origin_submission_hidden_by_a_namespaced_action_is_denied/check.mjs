import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const submissions = []
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.find(attribute => attribute.name === name)?.value ?? null }
  getAttributeNS(namespace, name) {
    return this.attributes.find(attribute => attribute.namespace === (namespace || null) && attribute.name === name)?.value ?? null
  }
  setAttributeNS(namespace, name, value) {
    this.attributes.push({ namespace: namespace || null, name, value })
  }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
class HTMLElement extends Element {}
class HTMLFormElement extends HTMLElement {
  get elements() { return [] }
  get action() { return this.getAttributeNS(null, 'action') }
  requestSubmit() { submissions.push(this.getAttributeNS(null, 'action')) }
}
globalThis.location = new URL('https://app.example/')
globalThis.document = {
  baseURI: 'https://app.example/',
  createElement: tag => tag === 'form' ? new HTMLFormElement(tag) : new HTMLElement(tag),
  createAttributeNS() {}
}
Object.assign(globalThis, { Element, HTMLElement, HTMLFormElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLElement('main') })
assert.equal(app.start(), true)
const denied = app.is_denied()
assert.deepEqual(submissions, [])
assert.equal(denied, true)
