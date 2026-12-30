import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let reads = 0
class Node {
  parent = null
  get parentNode() { return this.parent }
}
class Element extends Node {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  attributes = new Map()
  value = ''
  constructor(tag) {
    super()
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  getAttribute(name) { return this.attributes.get(name) ?? null }
  setAttribute(name, value) { this.attributes.set(name, value) }
  insertBefore(child) {
    child.parent = this
    this.childNodes.push(child)
    const name = child.getAttribute('name')
    if (this.localName !== 'form' || !name) return
    Object.defineProperty(this, name, {
      get() {
        if (++reads > 1000) throw new Error('The ancestor walk does not end')
        return child
      }
    })
  }
}
globalThis.document = { createElement: tag => new Element(tag), createAttribute() {} }
globalThis.Node = Node
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(app.read(), true)
