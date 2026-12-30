import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const classes = new Set()
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = new Map()
  constructor(tag) { this.localName = tag }
  get classList() {
    return { toggle(name, enabled) { enabled ? classes.add(name) : classes.delete(name) } }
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
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(app.highlight(), true)
assert.deepEqual([...classes], ['active'])
