import assert from 'node:assert/strict'
import { openSync, readFileSync } from 'node:fs'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const errors = program + '.stderr'
const wasi = new WASI({ version: 'preview1', args: ['app'], stderr: openSync(errors, 'w') })
const imports = wasi.getImportObject()
const host = imports.wasi_snapshot_preview1
const { fd_write } = host
const again = 6
let busy = true
host.fd_write = (...call) => {
  if (!busy) return fd_write(...call)
  busy = false
  return again
}
host.poll_oneoff = (subscriptions, events, count, received) => {
  const memory = new DataView(instance.exports.memory.buffer)
  new Uint8Array(memory.buffer, events, 32).fill(0)
  memory.setUint32(received, 1, true)
  return 0
}
const { instance } = await WebAssembly.instantiate(readFileSync(program), imports)
assert.equal(wasi.start(instance), 101)
assert.match(readFileSync(errors, 'utf8'), /^panic: the report\n/)
