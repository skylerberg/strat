import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  listeners = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
  addEventListener(type, listener) { this.listeners.push(listener) }
}
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)

const outer = root.childNodes[0], inner = outer.childNodes[0]
const [capturing, bubbling] = outer.listeners
const files = [{ name: 'data.bin', type: '', size: 3, lastModified: 1 }]
const drop = { type: 'drop', target: inner, dataTransfer: { types: ['Files'], files, dropEffect: 'none', getData: () => '' } }
for (const listener of [capturing, ...inner.listeners, bubbling]) listener(drop)
assert.equal(app.count_files(), 1n)
