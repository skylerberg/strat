import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  classes = new Set()
  classList = { toggle: name => this.classes.add(name) }
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.remove()
    child.parentNode = this
    this.childNodes.push(child)
  }
  remove() {
    const siblings = this.parentNode?.childNodes
    if (siblings) siblings.splice(siblings.indexOf(this), 1)
    this.parentNode = null
  }
}
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [item] = root.childNodes
assert.equal(app.wrap(), true)
assert.equal(root.childNodes[0].localName, 'section')
assert.equal(root.childNodes[0].childNodes[0], item)
assert.equal(item.classes.has('wrapped'), true)
