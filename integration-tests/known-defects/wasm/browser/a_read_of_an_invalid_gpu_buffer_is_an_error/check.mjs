import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.GPUBufferUsage = { MAP_READ: 1, COPY_SRC: 4, COPY_DST: 8 }
globalThis.GPUMapMode = { READ: 1 }

function createDevice() {
  const scopes = []
  function report(message) {
    const scope = scopes.findLast(entry => entry.filter === 'validation')
    if (scope) scope.error ??= { message }
  }
  return {
    limits: {},
    lost: new Promise(() => {}),
    destroy() {},
    pushErrorScope(filter) { scopes.push({ filter, error: null }) },
    popErrorScope: async () => scopes.pop().error,
    createBuffer({ size, usage }) {
      const valid = !(usage & 1) || !(usage & ~9)
      if (!valid) report('MAP_READ can only be combined with COPY_DST')
      return {
        size,
        usage,
        valid,
        mapAsync: async () => {},
        getMappedRange: () => new ArrayBuffer(size),
        unmap() {},
        destroy() {}
      }
    },
    createCommandEncoder() {
      let valid = true
      return {
        copyBufferToBuffer(source) { valid &&= source.valid },
        finish() {
          if (!valid) report('The source buffer is invalid')
          return {}
        }
      }
    },
    queue: { submit() {} }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: { requestAdapter: async () => ({ requestDevice: async () => createDevice() }) }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.read(4), true)
assert.equal(await app.read(5), false)
