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
class Option extends Element {
  selected = false
  get value() { return this.getAttribute('value') ?? '' }
}
class Select extends Element {
  get value() { return this.childNodes.find(option => option.selected)?.value ?? '' }
  set value(value) {
    const match = this.childNodes.find(option => option.value === value)
    for (const option of this.childNodes) option.selected = option === match
  }
}
globalThis.document = {
  createElement: tag => tag === 'select' ? new Select(tag) : new Option(tag),
  createAttribute() {}
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const options = root.childNodes[0].childNodes
assert.deepEqual(options.map(option => option.selected), [true, true])
assert.equal(app.choose_red(), true)
assert.deepEqual(options.map(option => option.selected), [true, false])
