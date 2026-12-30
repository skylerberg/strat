import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const directory = {
  getDirectoryHandle: async () => directory,
  async *values() {
    yield { kind: 'file', name: '\u{ff5e}' }
    yield { kind: 'file', name: '\u{1f600}' }
  }
}
Object.defineProperty(navigator, 'storage', { value: { getDirectory: async () => directory } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'app' })
assert.equal(await app.names_are_sorted(), true)
