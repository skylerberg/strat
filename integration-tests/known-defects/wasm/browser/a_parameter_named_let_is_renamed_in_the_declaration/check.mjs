import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const declarations = readFileSync(program.replace(/\.wasm$/, '.d.mts'), 'utf8')
assert.match(declarations, /readonly double: \(_let: number\) => number/)
