import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const data = dirname(program)
writeFileSync(join(data, 'note.txt'), 'note')
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { dataX: data } })
const imports = wasi.getImportObject()
const host = imports.wasi_snapshot_preview1
const { fd_prestat_dir_name } = host
host.fd_prestat_dir_name = (descriptor, path, length) => {
  const status = fd_prestat_dir_name(descriptor, path, length)
  if (status !== 0) return status
  const name = new Uint8Array(instance.exports.memory.buffer, path, length)
  name[name.indexOf(0x58)] = 0xff
  return status
}
const { instance } = await WebAssembly.instantiate(readFileSync(program), imports)
assert.equal(wasi.start(instance), 0)
