import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Text {
  nodeType = 3
  parentNode = null
  childNodes = []
  constructor(data) { this.data = data }
}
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
  get value() { return this.attributes.get('value') ?? this.childNodes.map(child => child.data).join('') }
  set value(value) { this.attributes.set('value', value) }
  setAttribute(name, value) { this.attributes.set(name, value) }
  closest() { return null }
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
globalThis.document = { createElement: tag => new Element(tag), createTextNode: data => new Text(data) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('select')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [option] = root.childNodes
assert.equal(option.value, 'Red')
assert.equal(app.translate(), true)
assert.equal(option.childNodes[0].data, 'Rouge')
assert.equal(option.value, 'Red')
