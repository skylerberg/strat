import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 20))
let openWindow
globalThis.document = {
  pictureInPictureEnabled: true,
  pictureInPictureElement: null,
  async exitPictureInPicture() { this.pictureInPictureElement = null }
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
class HTMLMediaElement extends Element {}
class HTMLVideoElement extends HTMLMediaElement {
  async requestPictureInPicture() {
    await new Promise(resolve => { openWindow = resolve })
    document.pictureInPictureElement = this
    return {}
  }
}
Object.assign(globalThis, { Element, HTMLMediaElement, HTMLVideoElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLVideoElement() })
assert.equal(app.start(), true)
assert.equal(await app.enter_briefly(), true)
openWindow()
await turn()
assert.equal(document.pictureInPictureElement, null)
