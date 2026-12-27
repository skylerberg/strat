import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

function services(files, bindings, lifetime = new AbortController()) {
  const source = files.map(file => readFileSync(new URL(`../../standard/system/browser/${file}.js`, import.meta.url), 'utf8')).join('\n')
  return Function('host', 'platform', 'lifetime', source + '\nreturn { ' + bindings + ' }')({}, {}, lifetime)
}

function portLifetime(drain) {
  const { peers, ports, peerChannel, closed } = services(
    ['codec', 'resources', 'operations', 'queue', 'ports', 'peers'], 'peers, ports, peerChannel, closed')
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

export function checkServices() {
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
