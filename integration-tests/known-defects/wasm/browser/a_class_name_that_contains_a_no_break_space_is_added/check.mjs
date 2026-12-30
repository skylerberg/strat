import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class TokenList {
  tokens = new Set()
  toggle(token, force) {
    if (!token) throw new DOMException('Empty token', 'SyntaxError')
    if (/[\t\n\f\r ]/.test(token)) throw new DOMException('Whitespace in token', 'InvalidCharacterError')
    if (force) this.tokens.add(token)
    else this.tokens.delete(token)
    return force
  }
}
class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  classList = new TokenList()
  constructor(tag) {
    this.localName = tag
    this.tagName = tag.toUpperCase()
  }
  closest() { return null }
  replaceChildren() { this.childNodes.length = 0 }
  addEventListener() {}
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
assert.deepEqual([...root.childNodes[0].classList.tokens], ['a\u00a0b'])
