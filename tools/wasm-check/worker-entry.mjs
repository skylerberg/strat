import { instantiate } from './features.mjs'

const module = WebAssembly.compileStreaming(fetch('./features.wasm'))
async function run(parentPort) {
  const app = await instantiate(await module, { parentPort })
  await app.worker_entry()
}
if (globalThis.SharedWorkerGlobalScope && self instanceof SharedWorkerGlobalScope) {
  self.onconnect = event => run(event.ports[0])
} else {
  await run()
}
