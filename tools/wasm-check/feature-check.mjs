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
    const child = document.createElement('iframe')
    const loaded = new Promise(resolve => child.addEventListener('load', resolve, { once: true }))
    child.src = '/popup'
    root.after(child)
    await loaded
    const api = await instantiate(await fetch('./features.wasm'), {
      frames: { child }, parentPort: port1, root, signal: lifetime.signal, storageNamespace: 'features', templates: { badge },
      workers: { compute: './worker-entry.mjs' }, serviceWorkers: { offline: './offline/app.mjs' },
    })
    const exchange = api.frame_exchange(location.origin)
    window.dispatchEvent(new MessageEvent('message', {
      data: Uint8Array.of(7), source: child.contentWindow, origin: 'https://untrusted.invalid',
    }))
    check(await exchange, 'frame port filters wrong origins and preserves binary data')
    child.remove()
    const originalOpen = window.open
    try {
      window.open = url => {
        const frame = document.createElement('iframe')
        frame.src = url
        document.body.append(frame)
        return frame.contentWindow
      }
      const reply = api.popup_exchange(location.origin)
      window.postMessage('wrong source', location.origin)
      check(await reply, 'window port checks source and origin and closes with its owner')
    } finally {
      window.open = originalOpen
      document.querySelector('iframe[src$="/popup"]')?.remove()
    }
    check(await api.listen_parent(), 'register parent port')
    const queued = new Promise(resolve => port1.addEventListener('message', resolve, { once: true }))
    port2.postMessage(Uint8Array.of(42))
    await queued
    check(await api.receive_ready(), 'a committed receive survives sibling cancellation')
    port2.close()
    await checkMusic(api, root, check)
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
      globalThis.WebTransport = class {
        static supportsReliableOnly = false
        ready = Promise.resolve()
        closed = new Promise(resolve => { this.close = resolve })
        responseHeaders = new Headers({ 'x-session': 'ready' })
        constructor(url, options) {
          check(options.requireUnreliable && options.congestionControl === 'low-latency' &&
            options.protocols[0] === 'notes' && new Headers(options.headers).get('x-tag') === 'note', 'transport options')
          Object.assign(this, options)
        }
        createSendGroup() {
          return this.group = { async getStats() { return { bytesWritten: 3, bytesSent: 2, bytesAcknowledged: 1 } } }
        }
        async createUnidirectionalStream(options) {
          check(options.sendGroup === this.group && options.sendOrder === -7 && options.waitUntilAvailable, 'stream options')
          return writable()
        }
        async createBidirectionalStream(options) {
          return { readable: new ReadableStream(), writable: await this.createUnidirectionalStream(options) }
        }
      }
      check(await api.transport_options(), 'transport headers, incoming limits and send group lifetime')
    } finally { globalThis.WebTransport = nativeTransport }
    check(await api.offline_samples(), 'offline automation curve samples')
    if (globalThis.VideoFrame) check(await api.frame_properties(), 'video frame color space and metadata')
    if (globalThis.VideoEncoder && globalThis.VideoDecoder) check(await api.codec_test(), 'two VP8 frames and reset')
    if (globalThis.RTCPeerConnection) check(await api.peer_settings(), 'ICE configuration and sender controls')
    if (globalThis.RTCPeerConnection) check(await api.negotiate(), 'two local peers negotiate and report statistics')
    root.append(document.createElement('canvas'))
    check(await api.buffers_test(), 'WebGL 2 buffer update, readback and resource deletion')
    if (navigator.gpu && await navigator.gpu.requestAdapter()) {
      check(await api.gpu_bundles(`@vertex fn vertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
        let positions = array<vec2f, 3>(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));
        return vec4f(positions[i],0,1);
      }
      @fragment fn fragment() -> @location(0) vec4f { return vec4f(1,0,0,1); }`), 'WebGPU bundle occlusion query')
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

export async function checkMusic(api, root, check) {
  check(await api.listener_graph(), 'listener, channel configuration and parameter routing')
  let reset = false
  const stats = Object.getOwnPropertyDescriptor(AudioContext.prototype, 'playbackStats')
  try {
    Object.defineProperty(AudioContext.prototype, 'playbackStats', { configurable: true, value: {
      underrunDuration: 3.5, underrunEvents: 7, totalDuration: 42,
      averageLatency: 0.25, minimumLatency: 0.125, maximumLatency: 0.5,
      resetLatency() { reset = true }
    } })
    check(await api.stats_test() && reset, 'playback metrics and latency reset')
  } finally {
    if (stats) Object.defineProperty(AudioContext.prototype, 'playbackStats', stats)
    else delete AudioContext.prototype.playbackStats
  }
  const context = new AudioContext()
  try {
    const stream = document.createElement('audio')
    stream.srcObject = context.createMediaStreamDestination().stream
    root.append(document.createElement('audio'), stream)
    check(await api.media_sources(!!context.createMediaStreamTrackSource), 'audio sources follow managed element lifetime')
  } finally { await context.close() }
  const original = Object.getOwnPropertyDescriptor(navigator, 'requestMIDIAccess')
  const access = new EventTarget()
  const input = Object.assign(new EventTarget(), {
    type: 'input', id: 'keys', state: 'connected', connection: 'closed', name: 'Keyboard',
    async open() {
      this.connection = 'open'
      access.dispatchEvent(Object.assign(new Event('statechange'), { port: this }))
    },
    async close() { this.connection = 'closed' },
  })
  const output = Object.assign(new EventTarget(), {
    type: 'output', id: 'synth', state: 'connected', connection: 'closed',
    send(bytes, time) {
      check(time === 123 && String(bytes) === '144,60,100', 'MIDI timestamp and bytes')
      this.connection = 'open'
      const data = bytes.slice()
      input.dispatchEvent(Object.assign(new Event('midimessage'), { data }))
      data.fill(0)
    },
    clear() { this.cleared = true },
    async close() { this.connection = 'closed' },
  })
  access.inputs = new Map([[input.id, input]])
  access.outputs = new Map([[output.id, output]])
  access.sysexEnabled = false
  try {
    Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async options => {
      check(options.software && !options.sysex, 'MIDI access flags')
      return access
    } })
    check(await api.midi_test() && output.cleared, 'MIDI state, messages and output queue')
    check(input.connection === 'closed' && output.connection === 'closed', 'MIDI release closes active ports')
  } finally {
    if (original) Object.defineProperty(navigator, 'requestMIDIAccess', original)
    else delete navigator.requestMIDIAccess
  }
}
