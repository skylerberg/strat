import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let finishLoad, showFrame
globalThis.document = { fonts: new Set() }
globalThis.FontFace = class {
  load() { return new Promise(resolve => { finishLoad = () => resolve(this) }) }
}
globalThis.requestAnimationFrame = callback => {
  showFrame = callback
  return 1
}
globalThis.cancelAnimationFrame = () => {}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
for (let delay = 0; delay < 12; delay++) {
  const result = app.count_loaded_fonts()
  await new Promise(resolve => setTimeout(resolve, 5))
  showFrame(0)
  for (let tick = 0; tick < delay; tick++) await null
  finishLoad()
  const loaded = Number(await result)
  await new Promise(resolve => setTimeout(resolve, 5))
  assert.equal(document.fonts.size, loaded, `after ${delay} ticks`)
  document.fonts.clear()
}
