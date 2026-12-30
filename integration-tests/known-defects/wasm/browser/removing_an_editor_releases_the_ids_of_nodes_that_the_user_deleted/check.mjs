import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() { this.childNodes = [] }
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
  remove() {
    const siblings = this.parentNode.childNodes
    siblings.splice(siblings.indexOf(this), 1)
    this.parentNode = null
  }
}
class Text {
  nodeType = 3
  parentNode = null
  childNodes = []
  constructor(data) { this.data = data }
  remove() {
    const siblings = this.parentNode.childNodes
    siblings.splice(siblings.indexOf(this), 1)
    this.parentNode = null
  }
}
globalThis.document = {
  createElement: tag => new Element(tag),
  createTextNode: data => new Text(data)
}
globalThis.Element = Element
globalThis.HTMLElement = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)

const [editor] = root.childNodes
assert.equal(editor.contentEditable, 'true')
editor.childNodes[0].remove()

assert.equal(app.clear(), true)
assert.equal(root.childNodes.length, 0)
assert.equal(app.rebuild(), true)
assert.equal(root.childNodes[0].childNodes[0].data, 'draft')
