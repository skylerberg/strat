import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const devices = []
function createDevice() {
  const device = {
    lost: new Promise(() => {}),
    addEventListener() {},
    removeEventListener() {},
    destroy() {},
    pushErrorScope() {},
    async popErrorScope() { return null },
    createShaderModule: () => ({}),
    createRenderPipelineAsync: async () => ({}),
    createCommandEncoder: () => ({
      beginRenderPass: () => ({ setPipeline() {}, draw() {}, end() {} }),
      finish: () => ({})
    }),
    queue: { submit() {}, async onSubmittedWorkDone() {} }
  }
  devices.push(device)
  return device
}
Object.defineProperty(navigator, 'gpu', {
  configurable: true,
  value: {
    getPreferredCanvasFormat: () => 'bgra8unorm',
    requestAdapter: async () => ({ requestDevice: async () => createDevice() })
  }
})
globalThis.document = {}
class Element {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
}
class HTMLCanvasElement extends Element {
  getContext() { return this.context }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })
const root = new HTMLCanvasElement()
let configuration = null
root.context = {
  canvas: root,
  configure(next) { configuration = next },
  unconfigure() { configuration = null },
  getConfiguration: () => configuration,
  getCurrentTexture: () => ({ createView: () => ({}) })
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root })
assert.equal(await app.start(), true)
const isListed = await app.first_device_owns_canvas()
assert.equal(devices.length, 2)
assert.equal(isListed, configuration?.device === devices[0])
