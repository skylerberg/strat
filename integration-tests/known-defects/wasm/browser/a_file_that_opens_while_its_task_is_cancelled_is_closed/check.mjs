import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 1))
let finishOpening, release
let open = 0
const file = { close() { open-- } }
const handle = {
  createSyncAccessHandle: () => new Promise(resolve => {
    finishOpening = () => {
      open++
      resolve(file)
    }
  })
}
const directory = {
  getDirectoryHandle: async () => directory,
  getFileHandle: async () => handle
}
globalThis.FileSystemFileHandle = class { createSyncAccessHandle() {} }
Object.defineProperty(navigator, 'storage', { value: { getDirectory: async () => directory }, configurable: true })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const hold = () => new Promise(resolve => { release = () => resolve() })
const app = await instantiate(readFileSync(program), { storageNamespace: 'app', application: { hold } })
for (let delay = 0; delay < 24; delay++) {
  finishOpening = release = undefined
  const call = app.open_until_released()
  while (!finishOpening || !release) await turn()
  release()
  for (let tick = 0; tick < delay; tick++) await null
  finishOpening()
  await call
  await turn()
  assert.equal(open, 0, `the file stays open when it opens ${delay} microtasks after the release`)
}
