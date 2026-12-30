import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const file = { kind: 'file', name: 'draft', async getFile() { return new Blob([]) } }
const directory = { kind: 'directory', async getFileHandle() { return file } }
const storage = { async getDirectory() { return { async getDirectoryHandle() { return directory } } } }
Object.defineProperty(navigator, 'storage', { configurable: true, value: storage })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'notes' })
assert.equal(await app.writing_is_unsupported(), true)
