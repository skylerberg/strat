import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class Document {
  get fonts() { return { check: () => true } }
}
globalThis.Document = Document
globalThis.document = new Document()
const form = { localName: 'form', name: 'fonts' }
Object.defineProperty(document, 'fonts', { get: () => form })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(app.has_font(), true)
