import { closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { WASI } from 'node:wasi'

export function run(bytes, { args = [], input = '', preopens = {}, imports } = {}) {
  const directory = mkdtempSync(join(tmpdir(), 'wasm-check-'))
  const source = join(directory, 'input')
  const output = join(directory, 'output')
  const errorOutput = join(directory, 'error')
  writeFileSync(source, input)
  const stdin = openSync(source, 'r')
  const stdout = openSync(output, 'w')
  const stderr = openSync(errorOutput, 'w')
  try {
    const wasi = new WASI({ version: 'preview1', args, env: {}, preopens, stdin, stdout, stderr })
    const host = wasi.getImportObject()
    const memory = () => new DataView(instance.exports.memory.buffer)
    if (imports) Object.assign(host.wasi_snapshot_preview1, imports(memory, host.wasi_snapshot_preview1))
    const instance = new WebAssembly.Instance(new WebAssembly.Module(bytes), host)
    const status = wasi.start(instance)
    if (status !== 0) {
      const err = new Error(`exit status ${status}`)
      err.stderr = readFileSync(errorOutput, 'utf8')
      throw err
    }
    return readFileSync(output)
  } finally {
    closeSync(stdin)
    closeSync(stdout)
    closeSync(stderr)
    rmSync(directory, { recursive: true })
  }
}
