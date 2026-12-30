import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.GPUBufferUsage = { MAP_READ: 1, COPY_SRC: 4, COPY_DST: 8 }
globalThis.GPUMapMode = { READ: 1 }
const turn = () => new Promise(resolve => setTimeout(resolve, 5))

function createDevice() {
  const { promise: lost, resolve: lose } = Promise.withResolvers()
  return {
    limits: {},
    lost,
    destroy() {},
    pushErrorScope() {},
    popErrorScope: async () => null,
    createBuffer: ({ size, usage }) => ({
      size,
      usage,
      async mapAsync() {
        lose({ reason: 'unknown', message: 'The GPU process ended' })
        await turn()
        throw new DOMException('The device is lost', 'AbortError')
      },
      unmap() {},
      destroy() {}
    }),
    createCommandEncoder: () => ({ copyBufferToBuffer() {}, finish: () => ({}) }),
    queue: { submit() {} }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: { requestAdapter: async () => ({ requestDevice: async () => createDevice() }) }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.read_is_cancelled(), false)
