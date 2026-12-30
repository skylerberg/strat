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
    this.shadowRoot = Object.assign(new Element('#shadow-root'), { nodeType: 11, host: this })
    return this.shadowRoot
  }
}
let points
const inDocument = node => node.getRootNode() === document
const selection = {
  rangeCount: 1,
  isCollapsed: true,
  direction: 'none',
  get anchorNode() { return points && inDocument(points[0]) ? points[0] : null },
  get anchorOffset() { return this.anchorNode ? points[1] : 0 },
  get focusNode() { return points && inDocument(points[2]) ? points[2] : null },
  get focusOffset() { return this.focusNode ? points[3] : 0 },
  setBaseAndExtent(...arguments_) { points = arguments_ },
  getComposedRanges({ shadowRoots = [] } = {}) {
    if (!points) return []
    const tree = points[0].getRootNode()
    const visible = tree === document || shadowRoots.includes(tree)
    const [startContainer, startOffset, endContainer, endOffset] = visible ? points
      : [tree.host.parentNode, 0, tree.host.parentNode, 1]
    return [{ startContainer, startOffset, endContainer, endOffset, collapsed: visible }]
  }
}
globalThis.document = {
  createElement: tag => new Element(tag),
  getSelection: () => selection
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new Element('main') })
assert.equal(app.start(), true)
assert.equal(app.select(), true)
assert.equal(app.selected_node(), 3)
