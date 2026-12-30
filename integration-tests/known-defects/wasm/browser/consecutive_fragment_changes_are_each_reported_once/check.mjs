import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const page = new EventTarget()
globalThis.addEventListener = page.addEventListener.bind(page)
globalThis.history = {}
globalThis.location = new URL('http://localhost/')

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(app.next_fragment(), 'none')

const urls = ['http://localhost/#first', 'http://localhost/#second']
for (const url of urls) {
  location.href = url
  page.dispatchEvent(new Event('popstate'))
}
for (const newURL of urls) page.dispatchEvent(Object.assign(new Event('hashchange'), { newURL }))

assert.equal(app.next_fragment(), '#first')
assert.equal(app.next_fragment(), '#second')
assert.equal(app.next_fragment(), 'none')
