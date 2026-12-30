import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
let release
const hold = () => new Promise(resolve => { release = () => resolve() })
const app = await instantiate(readFileSync(program), { application: { hold } })
const box = app.Mailbox.new()
const host = app.wait_for_host()
const closed = box.is_closed()
const pause = () => new Promise(resolve => setTimeout(resolve, 1000, 'still waiting'))
await pause()
assert.equal(box.close(), undefined)
assert.equal(await Promise.race([closed, pause()]), true)
release()
await host
