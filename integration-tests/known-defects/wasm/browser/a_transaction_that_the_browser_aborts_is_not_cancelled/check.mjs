import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let aborted = 0
const database = {
  close() {},
  transaction() {
    const transaction = {
      error: null,
      abort() {},
      objectStore: () => ({ put: () => ({}) })
    }
    setTimeout(() => {
      aborted++
      transaction.error = new DOMException('The connection was closed', 'AbortError')
      transaction.onabort()
      database.onclose?.()
    }, 5)
    return transaction
  }
}
globalThis.indexedDB = {
  open() {
    const opening = { result: database }
    setTimeout(() => opening.onsuccess(), 0)
    return opening
  }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'app' })
assert.equal(await app.commit_is_cancelled(), false)
assert.equal(aborted, 1)
