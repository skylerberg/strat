import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const data = join(dirname(program), 'data')
mkdirSync(join(data, 'inner'), { recursive: true })
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { '.': data } })
const imports = wasi.getImportObject()
const host = imports.wasi_snapshot_preview1
const { fd_readdir } = host
const headerSize = 24
host.fd_readdir = (descriptor, buffer, length, cookie, used) => {
  const status = fd_readdir(descriptor, buffer, length, cookie, used)
  if (status !== 0) return status
  const memory = new DataView(instance.exports.memory.buffer)
  const end = buffer + memory.getUint32(used, true)
  let entry = buffer
  while (entry + headerSize <= end) {
    memory.setUint8(entry + 20, 0)
    entry += headerSize + memory.getUint32(entry + 16, true)
  }
  return status
}
const { instance } = await WebAssembly.instantiate(readFileSync(program), imports)
assert.equal(wasi.start(instance), 0)
