import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { setImmediate } from 'node:timers/promises'

let enter
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  shadowRoot = null
  childNodes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  getRootNode() {
    let node = this
    while (node.parentNode) node = node.parentNode
    return node.nodeType === 11 ? node : document
  }
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
  attachShadow() {
    this.shadowRoot = Object.assign(new Element('#shadow-root'), { nodeType: 11, host: this, fullscreenElement: null })
    return this.shadowRoot
  }
  requestFullscreen() {
    return new Promise(resolve => {
      enter = () => {
        const tree = this.getRootNode()
        tree.fullscreenElement = this
        document.fullscreenElement = tree.host ?? this
        resolve()
      }
    })
  }
}
globalThis.document = {
  fullscreenEnabled: true,
  fullscreenElement: null,
  createElement: tag => new Element(tag),
  addEventListener() {},
  removeEventListener() {},
  async exitFullscreen() {
    const { shadowRoot } = document.fullscreenElement
    if (shadowRoot) shadowRoot.fullscreenElement = null
    document.fullscreenElement = null
  }
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(await app.cancel_fullscreen(), true)
enter()
await setImmediate()
assert.equal(document.fullscreenElement, null)
