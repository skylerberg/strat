import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let upgraded = false
globalThis.indexedDB = {
  open() {
    const request = {
      error: null,
      result: { createObjectStore() { upgraded = true }, close() {} },
      transaction: { abort() {} }
    }
    setTimeout(() => {
      request.onupgradeneeded({ target: request })
      request.result = undefined
      request.error = new DOMException('The upgrade transaction was aborted', 'AbortError')
      request.onerror({ target: request })
    }, 0)
    return request
  }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'notes' })
const isCancelled = await app.opening_is_cancelled()
assert.equal(upgraded, true)
assert.equal(isCancelled, false)
