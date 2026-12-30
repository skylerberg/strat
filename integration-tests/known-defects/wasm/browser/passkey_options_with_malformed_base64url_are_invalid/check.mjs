import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

class PublicKeyCredential {
  static parseRequestOptionsFromJSON(options) {
    if (!/^[A-Za-z0-9_-]*$/.test(options.challenge)) throw new DOMException('Malformed base64url', 'EncodingError')
    return { challenge: Buffer.from(options.challenge, 'base64url') }
  }
  toJSON() { return {} }
}
globalThis.PublicKeyCredential = PublicKeyCredential
const credentials = { get: async () => new PublicKeyCredential() }
Object.defineProperty(navigator, 'credentials', { value: credentials })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.refuses('{"challenge":"AAAA"}'), false)
assert.equal(await app.refuses('{'), true)
assert.equal(await app.refuses('{"challenge":"!!"}'), true)
