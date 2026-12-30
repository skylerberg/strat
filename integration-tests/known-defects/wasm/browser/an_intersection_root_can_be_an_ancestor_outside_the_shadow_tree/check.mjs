import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Node {
  parentNode = null
  childNodes = []
  contains(node) {
    for (let current = node; current; current = current.parentNode) {
      if (current === this) return true
    }
    return false
  }
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
class ShadowRoot extends Node {
  nodeType = 11
}
class Element extends Node {
  nodeType = 1
  ownerDocument = document
  shadowRoot = null
  constructor(tag) {
    super()
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() {}
  attachShadow() { return this.shadowRoot = new ShadowRoot() }
}
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const observed = []
globalThis.IntersectionObserver = class {
  constructor(callback, options) { this.root = options.root }
  observe(node) { observed.push([node, this.root]) }
  disconnect() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [host] = root.childNodes
const [child] = host.shadowRoot.childNodes
assert.equal(app.watch(), true)
assert.equal(observed.length, 1)
assert.equal(observed[0][0], child)
assert.equal(observed[0][1], host)
