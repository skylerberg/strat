import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const device = {
  limits: {},
  lost: new Promise(() => {}),
  destroy() {},
  pushErrorScope() {},
  popErrorScope: async () => null,
  createBuffer: () => ({ destroy() {} }),
  queue: {
    writeBuffer(buffer, offset, data) {
      if (data.byteLength % 4) throw new DOMException('The size is not a multiple of 4', 'OperationError')
    }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: { requestAdapter: async () => ({ requestDevice: async () => device }) }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.write_is_a_validation_error(), true)
