import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(app.halve(84), 42)
const later = app.halve_later(84)
assert.ok(later instanceof Promise)
assert.equal(await later, 42)
