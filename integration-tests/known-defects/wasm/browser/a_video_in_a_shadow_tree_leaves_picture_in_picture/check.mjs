import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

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
  removeEventListener() {}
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
    this.shadowRoot = Object.assign(new Element('#shadow-root'), { nodeType: 11, host: this, pictureInPictureElement: null })
    return this.shadowRoot
  }
}
class HTMLMediaElement extends Element {}
class HTMLVideoElement extends HTMLMediaElement {
  async requestPictureInPicture() {
    const tree = this.getRootNode()
    tree.pictureInPictureElement = this
    document.pictureInPictureElement = tree.host ?? this
    return {}
  }
}
globalThis.document = {
  pictureInPictureEnabled: true,
  pictureInPictureElement: null,
  createElement: tag => tag === 'video' ? new HTMLVideoElement(tag) : new Element(tag),
  async exitPictureInPicture() {
    const { shadowRoot } = document.pictureInPictureElement
    if (shadowRoot) shadowRoot.pictureInPictureElement = null
    document.pictureInPictureElement = null
  }
}
Object.assign(globalThis, { Element, HTMLMediaElement, HTMLVideoElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(await app.start(), true)
assert.equal(await app.enter(), true)
assert.equal(document.pictureInPictureElement, root.childNodes[0])
assert.equal(await app.leave(), true)
assert.equal(document.pictureInPictureElement, null)
