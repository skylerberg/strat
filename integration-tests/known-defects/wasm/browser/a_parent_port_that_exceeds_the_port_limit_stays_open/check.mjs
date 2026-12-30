import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const { port1, port2 } = new MessageChannel()
const outcome = new Promise(resolve => {
  port2.addEventListener('message', event => resolve([...event.data]))
  port2.addEventListener('close', () => resolve('closed'))
  port2.start()
})
const app = await instantiate(readFileSync(program), { parentPort: port1 })
assert.equal(app.reply_after_overflow(), true)
assert.deepEqual(await outcome, [7])
port2.close()
