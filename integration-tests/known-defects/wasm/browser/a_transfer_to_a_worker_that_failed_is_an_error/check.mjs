import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let worker
globalThis.Worker = class extends EventTarget {
  terminated = false
  received = 0
  constructor() {
    super()
    worker = this
  }
  postMessage() { if (!this.terminated) this.received++ }
  terminate() { this.terminated = true }
}
globalThis.location = new URL('http://localhost/')

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { workers: { job: '/job.js' } })
const job = app.Job.start()
assert.equal(job.transfer(), true)
assert.equal(worker.received, 1)
worker.dispatchEvent(new Event('error'))
assert.equal(worker.terminated, true)
assert.equal(job.transfer(), false)
