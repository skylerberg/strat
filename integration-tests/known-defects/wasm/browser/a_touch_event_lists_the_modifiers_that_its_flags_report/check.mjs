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
  replaceChildren() { this.childNodes = [] }
  addEventListener(type, listener) { this.listeners.push(listener) }
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
}
globalThis.document = { createElement: tag => new Element(tag) }
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const [surface] = root.childNodes
const [listener] = surface.listeners
listener({
  type: 'touchstart', target: surface, currentTarget: surface, timeStamp: 1, eventPhase: 2,
  cancelable: true, defaultPrevented: false, bubbles: true, composed: true, isTrusted: true,
  shiftKey: false, ctrlKey: true, altKey: false, metaKey: false,
  touches: [], targetTouches: [], changedTouches: []
})
assert.equal(app.lists_control(), true)
