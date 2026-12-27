import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

function services(files, bindings, lifetime = new AbortController(), runtime = {}) {
  const source = files.map(file => readFileSync(new URL(`../../standard/system/browser/${file}.js`, import.meta.url), 'utf8')).join('\n')
  return Function('host', 'platform', 'lifetime', 'view', 'active', source + '\nreturn { ' + bindings + ' }')({}, {}, lifetime, runtime.view, runtime.active)
}

function portLifetime(drain) {
  const { peers, ports, peerChannel, closed } = services(
    ['budget', 'codec', 'resources', 'operations', 'queue', 'workers/ports', 'webrtc/peers'], 'peers, ports, peerChannel, closed')
  const peer = {
    channels: new Set(), outputs: new Set(), pending: new Set(),
    controller: new AbortController(), connection: { close() {} }
  }
  const id = peers.add(peer)
  const channel = new EventTarget()
  channel.close = () => {}
  const port = peerChannel(peer, channel)
  channel.dispatchEvent(new MessageEvent('message', { data: Uint8Array.of(42) }))
  channel.dispatchEvent(new Event('close'))
  if (drain) {
    const task = {}
    const queue = ports.get(port).queue
    assert.equal(queue.poll(task), 3)
    assert.deepEqual(task.chunks.at(-1), Uint8Array.of(42))
    assert.equal(queue.poll(task), closed)
    assert.equal(peer.channels.size, 0)
  } else peers.close(id)
  assert.equal(ports.get(port), undefined)
}

function failedTransfer() {
  const { host, transfers, remaining } = services(['budget', 'codec', 'operations', 'resources', 'workers/ports'],
    'host, transfers, remaining: () => availableBytes', new AbortController(), {
      view: () => Uint8Array.of(42),
      active: { set headers(value) { throw new Error('delivery failed') } }
    })
  const capacity = remaining()
  assert.equal(host.web_workers_transfer_buffer(0, 1), -16)
  assert.equal(transfers.get(1), undefined)
  assert.equal(remaining(), capacity)
}

export function checkServices() {
  failedTransfer()
  const { webError } = services(['codec', 'operations'], 'webError')
  assert.equal(webError(new Error('unexpected')), -16)
  assert.equal(webError(42), -16)
  assert.equal(webError(new TypeError()), -4)
  assert.equal(webError(new DOMException('offline', 'NetworkError')), -11)
  const { inbox, overflow, remaining } = services(['budget', 'codec', 'queue'],
    'inbox, overflow, remaining: () => availableBytes')
  const first = inbox(8), second = inbox(8)
  const capacity = remaining()
  const view = new Uint8Array(4096).subarray(1, 2)
  first.push([view], 1, true)
  first.push([view], 1, true)
  second.push([view], 2)
  assert.equal(remaining(), capacity - 2)
  second.remove(2)
  const task = {}
  assert.equal(first.poll(task), 2)
  assert.equal(task.chunks[1].buffer.byteLength, 1)
  assert.equal(remaining(), capacity)
  const limited = services(['budget', 'codec', 'queue'], 'inbox, limit: size => { availableBytes = size }')
  limited.limit(1)
  const left = limited.inbox(8), right = limited.inbox(8)
  left.push([view])
  right.push([view])
  assert.equal(right.poll({}), overflow)
  left.stop(overflow)
  const next = limited.inbox(8)
  next.push([view])
  assert.equal(next.poll({}), 2)
  portLifetime(true)
  portLifetime(false)
  let shutdown
  const { resources } = services(['codec', 'resources'], 'resources', {
    signal: { addEventListener(name, listener) { shutdown = listener } }
  })
  const released = []
  const table = resources(2, value => {
    released.push(value)
    if (value === 1) throw new Error('release')
  })
  table.add(1)
  table.add(2)
  assert.throws(shutdown, AggregateError)
  assert.deepEqual(released, [1, 2])
  shutdown()
}
