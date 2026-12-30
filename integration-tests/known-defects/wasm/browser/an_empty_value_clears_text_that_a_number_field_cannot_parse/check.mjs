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
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.get(name) ?? null }
  setAttribute(name, value) { this.attributes.set(name, value) }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
class HTMLInputElement extends Element {
  displayed = ''
  get validity() { return { badInput: this.displayed !== '' && !Number.isFinite(Number(this.displayed)) } }
  get value() { return this.validity.badInput ? '' : this.displayed }
  set value(value) { this.displayed = Number.isFinite(Number(value)) ? value : '' }
}
globalThis.document = {
  createElement: tag => new HTMLInputElement(tag),
  createAttribute() {}
}
Object.assign(globalThis, { Element, HTMLInputElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [field] = root.childNodes

field.displayed = '12'
assert.equal(app.clear(), true)
assert.equal(field.displayed, '')

field.displayed = '12e'
assert.equal(field.value, '')
assert.equal(app.clear(), true)
assert.equal(field.displayed, '')
