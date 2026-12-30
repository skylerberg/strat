import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const declarations = readFileSync(process.argv[2].replace(/\.wasm$/, '.d.mts'), 'utf8')
assert.match(declarations, /interface Record /)
assert.doesNotMatch(declarations, /(?<!globalThis\.)\bRecord</)
