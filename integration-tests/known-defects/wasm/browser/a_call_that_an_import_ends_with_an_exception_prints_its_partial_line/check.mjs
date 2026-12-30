import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const interrupt = () => { throw new Error('interrupted') }
const app = await instantiate(readFileSync(program), { application: { interrupt } })
const lines = []
console.log = line => lines.push(line)
assert.throws(() => app.announce(), /interrupted/)
assert.deepEqual(lines, ['partial'])
