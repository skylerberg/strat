import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const children = new WeakMap()
class Node {
  nodeType = 1
  constructor(nodes) { children.set(this, nodes) }
  get childNodes() { return children.get(this) }
}
class Element extends Node {
  ownerDocument = document
  constructor(tag, nodes = []) {
    super(nodes)
    this.localName = tag
  }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
}
class HTMLElement extends Element {}
globalThis.document = {}
Object.assign(globalThis, { Node, Element, HTMLElement })

const field = new HTMLElement('input')
const form = new HTMLElement('form', [field])
Object.defineProperty(form, 'childNodes', { get: () => field })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLElement('main', [form]) })
assert.equal(app.hydrate_field(), true)
