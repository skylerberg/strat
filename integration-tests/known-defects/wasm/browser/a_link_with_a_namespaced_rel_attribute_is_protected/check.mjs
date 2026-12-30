import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Element {
  nodeType = 1
  ownerDocument = document
  parentNode = null
  childNodes = []
  attributes = []
  constructor(tag) { this.localName = tag }
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
  insertBefore(child) {
    child.parentNode = this
    this.childNodes.push(child)
  }
  getAttribute(name) {
    return this.attributes.find(entry => entry.name === name)?.value ?? null
  }
  setAttribute(name, value) {
    const existing = this.attributes.find(entry => entry.name === name)
    if (existing) existing.value = value
    else this.attributes.push({ namespace: null, localName: name, name, value })
  }
  getAttributeNS(namespace, localName) {
    return this.attributes.find(entry => entry.namespace === (namespace || null) && entry.localName === localName)?.value ?? null
  }
  setAttributeNS(namespace, name, value) {
    const localName = name.split(':').pop()
    const existing = this.attributes.find(entry => entry.namespace === (namespace || null) && entry.localName === localName)
    if (existing) existing.value = value
    else this.attributes.push({ namespace: namespace || null, localName, name, value })
  }
}

globalThis.document = {
  baseURI: 'http://localhost/',
  createElement(tag) { return new Element(tag) },
  createAttribute() {},
  createAttributeNS() {},
  addEventListener() {},
  removeEventListener() {}
}
globalThis.Element = Element

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new Element('main')
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
const link = root.childNodes[0]
assert.equal(link.getAttributeNS(null, 'target'), 'report')
const tokens = (link.getAttributeNS(null, 'rel') ?? '').split(' ')
assert.equal(tokens.includes('noopener'), true)
assert.equal(tokens.includes('noreferrer'), true)
