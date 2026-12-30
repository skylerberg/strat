import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 5))
let finishOpening, finishQuery
class FileHandle {
  createSyncAccessHandle() { return new Promise(resolve => { finishOpening = resolve }) }
}
globalThis.FileSystemFileHandle = FileHandle
const directory = {
  getDirectoryHandle: async () => directory,
  getFileHandle: async () => new FileHandle()
}
const storage = {
  getDirectory: async () => directory,
  persisted: () => new Promise(resolve => { finishQuery = resolve })
}
Object.defineProperty(navigator, 'storage', { value: storage })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'app' })
const leaks = []
for (let lead = 0; lead < 24; lead++) {
  finishOpening = finishQuery = undefined
  const file = { closed: false, close() { this.closed = true } }
  const call = app.open_until_the_query_answers()
  while (!finishOpening || !finishQuery) await turn()
  finishQuery(true)
  for (let tick = 0; tick < lead; tick++) await null
  finishOpening(file)
  await call
  await turn()
  if (!file.closed) leaks.push(lead)
}
assert.deepEqual(leaks, [])
