import { instantiate } from './features.mjs'

export async function checkFeatures(check) {
  const root = document.createElement('main')
  document.body.append(root)
  const lifetime = new AbortController()
  const badge = document.createElement('template')
  badge.content.append(document.createElement('span'))
  badge.content.firstChild.textContent = 'Badge'
  try {
    const { port1, port2 } = new MessageChannel()
    const api = await instantiate(await fetch('./features.wasm'), {
      parentPort: port1, root, signal: lifetime.signal, storageNamespace: 'features', templates: { badge },
      workers: { compute: './worker-entry.mjs' }, serviceWorkers: { offline: './offline/app.mjs' },
    })
    check(await api.listen_parent(), 'register parent port')
    const queued = new Promise(resolve => port1.addEventListener('message', resolve, { once: true }))
    port2.postMessage(Uint8Array.of(42))
    await queued
    check(await api.receive_ready(), 'a committed receive survives sibling cancellation')
    port2.close()
    const Recorder = globalThis.MediaRecorder
    try {
      globalThis.MediaRecorder = class {
        static isTypeSupported() { return true }
        mimeType = 'audio/webm'
        start() { this.state = 'recording' }
        stop() {
          this.state = 'inactive'
          this.ondataavailable({ data: new Blob([Uint8Array.of(1, 2)]) })
          this.ondataavailable({ data: new Blob([Uint8Array.of(3)]) })
          this.onstop()
        }
      }
      check(await api.audio_test(), 'scheduled audio and final recording chunks')
    } finally {
      globalThis.MediaRecorder = Recorder
    }
    check(await api.transfer_bytes(), 'transfer detaches sender')
    check(await api.channel_test(), 'broadcast bytes')
    check(await api.locked(), 'exclusive lock')
    check(await api.worker_test(false), 'dedicated Strat worker')
    if (globalThis.SharedWorker) check(await api.worker_test(true), 'shared Strat worker')
    const editor = document.createElement('div')
    editor.textContent = 'abc'
    const control = document.createElement('input')
    control.value = 'draft'
    root.append(editor, control, document.createElement('section'))
    check(await api.edit_test() && root.children[1] === control, 'hydrate, edit and clone into a shadow root')
    check(await api.detach() && !root.childNodes.length, 'release hydrated root')
    const form = document.createElement('form')
    const input = document.createElement('input')
    input.name = 'query'
    input.defaultValue = 'initial'
    input.value = 'edited'
    form.append(input)
    root.append(form)
    let submitted = false
    form.onsubmit = event => { submitted = !event.defaultPrevented; event.preventDefault() }
    check(await api.form_test() && submitted && input.value === 'initial', 'validation, data, submit and reset')
    check(await api.detach() && await api.history_test(), 'history bytes and page state')
    history.replaceState(null, '', '/')
    const offline = api.watch()
    dispatchEvent(new Event('offline'))
    check(await offline, 'window subscription')
    check(await api.denied_service(), 'worker approval cannot register a service worker')
    check(await api.offline_test(), 'registration and cache lifecycle')
    root.append(document.createElement('canvas'))
    check(await api.offscreen_test(), 'offscreen path and bitmap')
    check(await api.gpu_test(`@group(0) @binding(0) var<storage, read_write> data: array<u32>;
      @compute @workgroup_size(1) fn main() { data[0] *= 2u; }`), 'WebGPU compute when available')
    if (globalThis.RTCPeerConnection) check(await api.peer_test(), 'peer channel cleanup')
    root.append(document.createElement('div'))
    check(await api.animation_test(), 'animation timing, cleanup and fonts')
    check(await api.identity_test(), 'nonextractable Web Crypto key round trip and permission query')
    check(await api.source_test(), 'EventSource named message and ID')
    const nativeFetch = globalThis.fetch
    try {
      globalThis.fetch = async request => new Response(await request.arrayBuffer())
      check(await api.upload_test(), 'streaming request body')
    } finally { globalThis.fetch = nativeFetch }
    check(await api.intl_test(), 'locale operations and UTF-8 segment boundaries')
    let released = false
    const replacements = {
      geolocation: { getCurrentPosition(resolve) { resolve({ coords: { latitude: 1.5, longitude: 3, accuracy: 1 }, timestamp: 0 }) } },
      wakeLock: { async request() { return { addEventListener() {}, async release() { released = true } } } },
      share: async () => { throw new DOMException('cancel', 'AbortError') },
    }
    try {
      for (const [key, value] of Object.entries(replacements)) Object.defineProperty(navigator, key, { configurable: true, value })
      check(await api.device_test() && released, 'geolocation, sharing and wake lock release')
    } finally {
      for (const key of Object.keys(replacements)) delete navigator[key]
    }
    check(await api.timing_test(), 'user measures and resource timing')
    const nativeTransport = globalThis.WebTransport
    const writes = []
    const readable = (...items) => new ReadableStream({ start(controller) {
      for (const item of items) controller.enqueue(item)
      controller.close()
    } })
    const writable = () => new WritableStream({ write(chunk) { writes.push(String(chunk)) } })
    try {
      globalThis.WebTransport = class {
        ready = Promise.resolve()
        closed = new Promise(resolve => { this.close = resolve })
        datagrams = { maxDatagramSize: 2, readable: readable(new Uint8Array(), Uint8Array.of(9)), writable: writable() }
        incomingUnidirectionalStreams = readable(readable(Uint8Array.of(7)))
        incomingBidirectionalStreams = readable({ readable: new ReadableStream(), writable: writable() })
        async createUnidirectionalStream() { return writable() }
      }
      check(await api.transport_test() && writes.join('|') === '8|1,2', 'transport boundaries and teardown')
    } finally { globalThis.WebTransport = nativeTransport }
    check(await api.offline_samples(), 'offline automation curve samples')
    if (globalThis.VideoEncoder && globalThis.VideoDecoder) check(await api.codec_test(), 'two VP8 frames and reset')
    if (globalThis.RTCPeerConnection) check(await api.negotiate(), 'two local peers negotiate and report statistics')
    root.append(document.createElement('canvas'))
    check(await api.buffers_test(), 'WebGL 2 buffer update, readback and resource deletion')
    if (navigator.gpu && await navigator.gpu.requestAdapter()) {
      check(await api.gpu_buffers(`@group(0) @binding(0) var<storage, read_write> data: array<u32>;
        @compute @workgroup_size(1) fn main() { data[0] *= 2u; }`), 'WebGPU managed buffers')
    }
    const alt = { alternateSetting: 3, interfaceClass: 1, interfaceSubclass: 0, interfaceProtocol: 0,
      endpoints: [{ endpointNumber: 1, direction: 'in', type: 'isochronous', packetSize: 64 }] }
    const iface = { interfaceNumber: 2, claimed: false, alternate: alt, alternates: [alt] }
    const config = { configurationValue: 1, interfaces: [iface] }
    const data = new DataView(Uint8Array.of(0, 4, 5).buffer, 1, 2)
    const usb = {
      opened: false, configurations: [config], vendorId: 4660, productId: 1,
      usbVersionMajor: 2, usbVersionMinor: 0, usbVersionSubminor: 0, deviceClass: 1, deviceSubclass: 0,
      deviceProtocol: 0, deviceVersionMajor: 1, deviceVersionMinor: 0, deviceVersionSubminor: 0,
      async open() { this.opened = true },
      async close() { this.opened = false },
      async selectConfiguration(value) { check(value === 1, 'configuration'); this.configuration = config },
      async claimInterface(number) { check(number === 2, 'claim'); iface.claimed = true },
      async selectAlternateInterface(number, setting) { check(number === 2 && setting === 3, 'alternate') },
      async releaseInterface() { iface.claimed = false },
      async controlTransferIn(setup, size) {
        check(setup.requestType === 'vendor' && setup.recipient === 'interface' && setup.request === 7 && size === 2, 'setup packet')
        return { status: 'ok', data }
      },
      async controlTransferOut(_, bytes) { return { status: 'ok', bytesWritten: bytes.length } },
      async transferIn() { return { status: 'stall', data: null } },
      async transferOut(_, bytes) { return { status: 'ok', bytesWritten: bytes.length } },
      async clearHalt(direction, endpoint) { check(direction === 'in' && endpoint === 3, 'clear halt') },
      async isochronousTransferIn() { return { data, packets: [{ data, status: 'ok' }, { status: 'babble', data: null }] } },
      async isochronousTransferOut() { return { packets: [{ status: 'ok', bytesWritten: 2 }, { status: 'stall', bytesWritten: 0 }] } },
    }
    Object.defineProperty(navigator, 'usb', { configurable: true, value: { getDevices: async () => [usb] } })
    try { check(await api.usb_test() && !usb.opened && !iface.claimed, 'USB transfer status and lifecycle') }
    finally { delete navigator.usb }
  } finally {
    lifetime.abort()
    root.remove()
  }
}
