import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  listened = []
  constructor(tag) {
    this.localName = tag
    this.tagName = tag.toUpperCase()
  }
  closest() { return null }
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener(name) { this.listened.push(name) }
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
globalThis.window = { addEventListener() {}, removeEventListener() {} }
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.deepEqual(root.childNodes[0].listened, ['resize'])
