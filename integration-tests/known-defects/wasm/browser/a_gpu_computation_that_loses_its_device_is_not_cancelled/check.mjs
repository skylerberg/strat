import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.GPUBufferUsage = { MAP_READ: 1, COPY_SRC: 4, COPY_DST: 8, STORAGE: 128 }
globalThis.GPUMapMode = { READ: 1 }
const turn = () => new Promise(resolve => setTimeout(resolve, 5))

function createDevice() {
  const { promise: lost, resolve: lose } = Promise.withResolvers()
  return {
    limits: { maxComputeWorkgroupsPerDimension: 65535 },
    lost,
    destroy() {},
    addEventListener() {},
    removeEventListener() {},
    pushErrorScope() {},
    popErrorScope: async () => null,
    createShaderModule: () => ({}),
    createComputePipelineAsync: async () => ({ getBindGroupLayout: () => ({}) }),
    createBindGroup: () => ({}),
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
    createCommandEncoder: () => ({
      beginComputePass: () => ({ setPipeline() {}, setBindGroup() {}, dispatchWorkgroups() {}, end() {} }),
      copyBufferToBuffer() {},
      finish: () => ({})
    }),
    queue: { writeBuffer() {}, submit() {}, onSubmittedWorkDone: async () => {} }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: { requestAdapter: async () => ({ requestDevice: async () => createDevice() }) }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.computation_is_cancelled(), false)
