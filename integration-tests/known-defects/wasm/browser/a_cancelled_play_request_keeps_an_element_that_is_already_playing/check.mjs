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
class HTMLMediaElement extends Element {
  paused = true
  requests = 0
  play() {
    this.requests++
    if (!this.paused) return new Promise(() => {})
    this.paused = false
    return Promise.resolve()
  }
  pause() { this.paused = true }
}
globalThis.document = {
  createElement: tag => tag === 'video' ? new HTMLMediaElement(tag) : new Element(tag),
  addEventListener() {},
  removeEventListener() {}
}
globalThis.Element = Element
globalThis.HTMLMediaElement = HTMLMediaElement

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(await app.cancel_repeated_play(), true)
assert.equal(root.childNodes[0].requests, 2)
assert.equal(root.childNodes[0].paused, false)
