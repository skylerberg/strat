import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.GPUBufferUsage = { MAP_READ: 1, COPY_SRC: 4, COPY_DST: 8, STORAGE: 128 }
globalThis.GPUMapMode = { READ: 1 }
const minimumBindingSize = 16
class Device extends EventTarget {
  limits = { maxComputeWorkgroupsPerDimension: 65535 }
  lost = new Promise(() => {})
  scopes = []
  queue = {
    writeBuffer() {},
    submit: commands => {
      if (commands.some(command => command.invalid)) this.report('Invalid command buffer')
    },
    onSubmittedWorkDone: async () => {}
  }
  report(message) {
    const scope = this.scopes.findLast(({ filter }) => filter === 'validation')
    if (scope) scope.error ??= { message }
  }
  pushErrorScope(filter) { this.scopes.push({ filter, error: null }) }
  async popErrorScope() { return this.scopes.pop().error }
  destroy() {}
  createShaderModule() { return {} }
  async createComputePipelineAsync() { return { getBindGroupLayout: () => ({}) } }
  createBuffer({ size, usage }) {
    const bytes = new Uint8Array(size)
    return { size, usage, async mapAsync() {}, getMappedRange: () => bytes.buffer, unmap() {}, destroy() {} }
  }
  createBindGroup({ entries }) {
    const invalid = entries[0].resource.buffer.size < minimumBindingSize
    if (invalid) this.report('The binding is smaller than the minimum binding size')
    return { invalid }
  }
  createCommandEncoder() {
    let invalid = false
    return {
      beginComputePass: () => ({
        setPipeline() {},
        setBindGroup(index, group) { invalid ||= group.invalid },
        dispatchWorkgroups() {},
        end() {}
      }),
      copyBufferToBuffer() {},
      finish: () => {
        if (invalid) this.report('Invalid command encoder')
        return { invalid }
      }
    }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: { requestAdapter: async () => ({ requestDevice: async () => new Device() }) }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.compute(), false)
