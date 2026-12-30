import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const job = app.Job.new(7)
assert.equal(job.run(), 7)
assert.equal(job.dispose(), undefined)
await app.pause()
