import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
let closeSession
globalThis.WebTransport = class {
  ready = Promise.resolve()
  constructor() {
    let resolveClosed
    this.closed = new Promise(resolve => { resolveClosed = resolve })
    this.incomingBidirectionalStreams = new ReadableStream({
      start(controller) {
        closeSession = () => {
          resolveClosed({ closeCode: 0, reason: '' })
          controller.close()
        }
      }
    })
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const accepting = app.accept()
await turn()
closeSession()
assert.equal(await accepting, 'end')
