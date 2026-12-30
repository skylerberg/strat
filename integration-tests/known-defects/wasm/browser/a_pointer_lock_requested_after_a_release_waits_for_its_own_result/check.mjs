import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let released = false
const announce = () => document.dispatchEvent(new Event('pointerlockchange'))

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
  requestPointerLock() {
    setTimeout(() => {
      if (released) {
        released = false
        announce()
      }
      setTimeout(() => {
        document.pointerLockElement = this
        announce()
      }, 0)
    }, 0)
  }
}

class Document extends EventTarget {
  pointerLockElement = null
  createElement(tag) { return new Element(tag) }
  exitPointerLock() {
    this.pointerLockElement = null
    released = true
  }
}
globalThis.document = new Document()
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(await app.lock(), true)
assert.equal(await app.lock_again(), true)
assert.equal(document.pointerLockElement, root.childNodes[0])
