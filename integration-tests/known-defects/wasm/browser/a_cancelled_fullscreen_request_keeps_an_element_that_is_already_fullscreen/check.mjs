import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { setImmediate } from 'node:timers/promises'

let finish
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
  requestFullscreen() {
    if (document.fullscreenElement === this) return new Promise(resolve => { finish = resolve })
    document.fullscreenElement = this
    return Promise.resolve()
  }
}
globalThis.document = {
  fullscreenEnabled: true,
  fullscreenElement: null,
  createElement: tag => new Element(tag),
  addEventListener() {},
  removeEventListener() {},
  async exitFullscreen() { document.fullscreenElement = null }
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(await app.cancel_repeated_request(), true)
assert.equal(typeof finish, 'function')
finish()
await setImmediate()
assert.equal(document.fullscreenElement === root.childNodes[0], true)
