import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
class HTMLElement extends Element {
  set contentEditable(value) {
    if (!['inherit', 'true', 'false'].includes(value)) throw new DOMException('Unknown value', 'SyntaxError')
  }
}
globalThis.document = { createElement: tag => new HTMLElement(tag) }
Object.assign(globalThis, { Element, HTMLElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLElement('main') })
assert.equal(app.start(), true)
assert.equal(app.plain_text_is_unsupported(), true)
