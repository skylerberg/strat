import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
class Device extends EventTarget {
  limits = {}
  lost = new Promise(() => {})
  scopes = []
  queue = {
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
  async createRenderPipelineAsync() { return {} }
  createCommandEncoder() {
    let hasGroup = false, invalid = false
    return {
      beginRenderPass: () => ({
        setPipeline() {},
        setBindGroup() { hasGroup = true },
        draw() { invalid ||= !hasGroup },
        end() {}
      }),
      finish: () => {
        if (invalid) this.report('The bind group at index 0 is missing')
        return { invalid }
      }
    }
  }
}
Object.defineProperty(navigator, 'gpu', {
  value: {
    getPreferredCanvasFormat: () => 'bgra8unorm',
    requestAdapter: async () => ({ requestDevice: async () => new Device() })
  }
})
const context = {
  configure() {},
  unconfigure() {},
  getCurrentTexture: () => ({ createView: () => ({}) })
}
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
  getContext() { return context }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLCanvasElement() })
assert.equal(await app.start(), true)
assert.equal(await app.render(), false)
