import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const data = join(dirname(program), 'data')
mkdirSync(data, { recursive: true })
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { data } })
const imports = wasi.getImportObject()
const name = [0x63, 0x61, 0x66, 0xe9]
const headerSize = 24
const regularFile = 4
imports.wasi_snapshot_preview1.fd_readdir = (descriptor, buffer, length, cookie, used) => {
  const memory = new DataView(instance.exports.memory.buffer)
  memory.setBigUint64(buffer, 1n, true)
  memory.setBigUint64(buffer + 8, 1n, true)
  memory.setUint32(buffer + 16, name.length, true)
  memory.setUint32(buffer + 20, regularFile, true)
  name.forEach((byte, index) => memory.setUint8(buffer + headerSize + index, byte))
  memory.setUint32(used, headerSize + name.length, true)
  return 0
}
const { instance } = await WebAssembly.instantiate(readFileSync(program), imports)
assert.equal(wasi.start(instance), 0)
