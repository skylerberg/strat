import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const setting = {
  alternateSetting: 0, interfaceClass: 255, interfaceSubclass: 0, interfaceProtocol: 0, interfaceName: null,
  endpoints: [{ endpointNumber: 1, direction: 'in', type: 'bulk', packetSize: 64 }]
}
const configuration = {
  configurationValue: 1, configurationName: null,
  interfaces: [{ interfaceNumber: 0, claimed: false, alternate: null, alternates: [setting] }]
}
const device = {
  usbVersionMajor: 2, usbVersionMinor: 0, usbVersionSubminor: 0,
  deviceClass: 0, deviceSubclass: 0, deviceProtocol: 0, vendorId: 4660, productId: 1,
  deviceVersionMajor: 1, deviceVersionMinor: 0, deviceVersionSubminor: 0,
  manufacturerName: null, productName: null, serialNumber: null,
  opened: false, configuration, configurations: [configuration]
}
Object.defineProperty(navigator, 'usb', { value: { getDevices: async () => [device] } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.describe(), true)
