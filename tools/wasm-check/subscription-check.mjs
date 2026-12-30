export async function checkPolling(sync, root, check, until) {
  let notifications = 0
  const api = await sync.instantiate(await fetch('./sync.wasm'), { root, onEvents() { notifications++ } })
  check(api.mount_observers(), 'mount synchronous observers')
  const target = root.firstChild.firstChild
  function move(node, pointerId) {
    node.dispatchEvent(new PointerEvent('pointermove', { pointerId, bubbles: true }))
  }
  move(target, 1)
  move(target, 1)
  move(target, 2)
  move(root.lastChild, 2)
  target.click()
  move(target, 1)
  check(notifications === 0, 'defer host notification')
  await Promise.resolve()
  check(notifications === 1 && api.pointer() === '102/1' && api.pointer() === '102/2' &&
    api.pointer() === '103/2' && api.pointer() === 'click' && api.pointer() === '102/1' && api.pointer() === '',
    'coalesce adjacent moves by listener, target and pointer')

  check(api.hit_test(), 'focus and hit testing return mounted IDs')
  check(api.custom_event(), 'a custom byte payload bubbles to a mounted ancestor')
  check(api.invalid_custom(), 'invalid custom event JSON rejected before dispatch')
  target.dispatchEvent(new CustomEvent('painted', { bubbles: true, detail: { count: 1 } }))
  check(api.custom_json() === '{"count":1}', 'custom event copies JSON detail')
  check(api.visual_size(), 'visual viewport snapshot')
  const viewport = api.viewport_events()
  visualViewport.dispatchEvent(new Event('resize'))
  visualViewport.dispatchEvent(new Event('scroll'))
  check(viewport.poll() === 'resize' && viewport.poll() === 'scroll', 'visual viewport event order')
  viewport.stop()
  viewport.dispose()
  const originalMedia = window.matchMedia
  const query = matchMedia('(min-width: 1px)')
  try {
    window.matchMedia = text => text === query.media ? query : originalMedia.call(window, text)
    const media = api.media_events()
    query.dispatchEvent(new MediaQueryListEvent('change', { media: query.media, matches: true }))
    check(media.poll() === query.media, 'media change includes query')
    media.stop()
    media.dispose()
  } finally { window.matchMedia = originalMedia }
  const resize = api.resize()
  await until(() => resize.poll() === 'initial', 'initial resize')
  const initial = notifications
  target.style.width = '80px'
  await until(() => notifications > initial, 'resize notification')
  await new Promise(resolve => {
    const layout = new ResizeObserver(entries => {
      if (entries[0].contentRect.width !== 96) return
      layout.disconnect()
      resolve()
    })
    layout.observe(target)
    target.style.width = '96px'
  })
  check(notifications === initial + 1 && resize.poll() === 'resized' && resize.poll() === '', 'one notification per transition')
  const visible = api.intersection()
  await until(() => visible.poll() === 'visible', 'viewport intersection')
  const changes = api.mutations(false)
  target.title = 'first'
  target.lang = 'en'
  await Promise.resolve()
  check(changes.poll() === '102/title 102/lang ', 'ordered mutation batch')
  target.title = 'queued'
  await Promise.resolve()
  check(changes.stop() && changes.stop() && changes.poll() === 'closed', 'unsubscribe discards queued records')
  const overflow = api.mutations(false)
  for (let i = 0; i <= 256; i++) target.title = String(i)
  await Promise.resolve()
  check(overflow.poll() === 'overflow' && overflow.stop(), 'mutation overflow requires resubscription')
  const sibling = api.mutations(true)
  move(target, 3)
  check(api.remove_container() && api.pointer() === '' && resize.poll() === 'closed' && visible.poll() === 'closed', 'subtree disconnect')
  root.lastChild.title = 'still observed'
  await Promise.resolve()
  check(sibling.poll() === '103/title ', 'independent sibling survives')
  api.stop()
  check(api.mount_observers() && sibling.poll() === 'closed', 'stale subscription after remount')
  for (const watch of [resize, visible, changes, overflow, sibling]) watch.dispose()
  api.stop()

  check(api.poll_history() === '', 'start history polling')
  history.replaceState(null, '', '#first')
  dispatchEvent(new PopStateEvent('popstate'))
  dispatchEvent(new HashChangeEvent('hashchange', { newURL: location.href }))
  history.replaceState(null, '', '#second')
  dispatchEvent(new PopStateEvent('popstate'))
  check(api.poll_history() === '#first' && api.poll_history() === '#second' && api.poll_history() === '', 'ordered navigation')
  check(api.stop_history() && api.stop_history(), 'stop history polling')
  history.replaceState(null, '', '/')
}

export async function checkWaits(api, root, check) {
  await checkGamepad(api, check)
  check(await api.mount_observers(), 'mount asynchronous observers')
  const observed = root.firstChild.firstChild
  const resize = await api.resize()
  check(await resize.wait() === 'initial', 'wait for resize')
  const changes = await api.mutations(false)
  check(await changes.cancel(), 'cancel one observer wait')
  const waiting = changes.wait()
  check(await changes.wait() === 'busy' && await changes.poll() === 'busy', 'one waiter per subscription')
  observed.title = 'delivered'
  check(await waiting === '102/title ', 'observation survives cancellation')
  const interrupted = changes.wait()
  check(await changes.stop() && await interrupted === 'closed', 'unsubscribe wakes observer')
  const removed = resize.wait()
  check(await api.remove_container() && await removed === 'closed', 'removal wakes observer')
  changes.dispose()
  resize.dispose()
  api.stop()
  const history = api.wait_history()
  check(await api.stop_history() && await history, 'unsubscribe wakes history waiter')
}

export async function checkSocketEnd(api, check) {
  const Native = globalThis.WebSocket
  let peer
  globalThis.WebSocket = class {
    static OPEN = 1
    static CLOSED = 3
    readyState = 1
    constructor() {
      peer = this
      queueMicrotask(() => this.onopen())
    }
    close() { this.readyState = 3 }
  }
  try {
    const stream = await api.connect()
    peer.onmessage({ data: '' })
    peer.onmessage({ data: 'end' })
    peer.onclose({ wasClean: true })
    check(await stream.next() === '' && await stream.next() === 'end', 'messages drain before EOF')
    check(await stream.next() === 'eof' && await stream.next() === 'closed', 'socket EOF delivered once')
    stream.dispose()
    const broken = await api.connect()
    const result = broken.next()
    peer.onclose({ wasClean: false })
    check(await result === 'network' && await broken.next() === 'closed', 'unclean peer close wakes receiver')
    broken.dispose()
    const large = await api.connect()
    peer.onmessage({ data: 'large' })
    check(peer.readyState === 3 && await large.next() === 'too large' && await large.next() === 'closed', 'oversized socket message')
    large.dispose()
  } finally {
    globalThis.WebSocket = Native
  }
}

async function checkGamepad(api, check) {
  const original = Object.getOwnPropertyDescriptor(navigator, 'getGamepads')
  const pad = {
    id: 'pad', index: 1, connected: true, timestamp: 42, mapping: 'standard', axes: [0.5], buttons: [],
    vibrationActuator: {
      effects: ['dual-rumble'],
      async playEffect(type, options) {
        check(type === 'dual-rumble' && options.duration === 42 && options.strongMagnitude === 0.5, 'rumble parameters')
        return 'complete'
      },
      async reset() { return 'preempted' }
    }
  }
  try {
    Object.defineProperty(navigator, 'getGamepads', { configurable: true, value: () => [null, pad] })
    check(await api.haptics(), 'gamepad effect validation and completion')
    const pads = await api.gamepad_events()
    dispatchEvent(Object.assign(new Event('gamepadconnected'), { gamepad: pad }))
    pad.connected = false
    dispatchEvent(Object.assign(new Event('gamepaddisconnected'), { gamepad: pad }))
    check(await pads.poll() === 'pad' && await pads.poll() === 'disconnected', 'gamepad snapshots include disconnect')
    await pads.stop()
    pads.dispose()
  } finally {
    if (original) Object.defineProperty(navigator, 'getGamepads', original)
    else delete navigator.getGamepads
  }
}
