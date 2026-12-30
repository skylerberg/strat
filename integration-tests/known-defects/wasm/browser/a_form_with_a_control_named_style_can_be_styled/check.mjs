import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = new Map()
  constructor(tag) {
    this.localName = tag
    this.tagName = tag.toUpperCase()
  }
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
  declarations = new Map()
  get style() {
    return {
      setProperty: (name, value) => this.declarations.set(name, value),
      removeProperty: name => this.declarations.delete(name)
    }
  }
}
class HTMLFormElement extends HTMLElement {}
class SVGElement extends Element {}
globalThis.CSS = { supports: () => true }
globalThis.document = {
  createElement: tag => tag === 'form' ? new HTMLFormElement(tag) : new HTMLElement(tag),
  createAttribute() {}
}
Object.assign(globalThis, { Element, HTMLElement, HTMLFormElement, SVGElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new HTMLElement('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [form] = root.childNodes
assert.equal(app.paint(), true)
assert.equal(root.childNodes.length, 1)
assert.equal(form.declarations.get('color'), 'red')
