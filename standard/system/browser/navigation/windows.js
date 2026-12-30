  const openedWindows = resources(32, entry => {
    for (const id of entry.ports) ports.close(id)
    if (!entry.peer.closed) entry.peer.close()
  })
  function windowDestination(address) {
    if (!globalThis.window) throw unsupported
    const url = new URL(address, location.href)
    if (url.username || url.password || !['https:', 'http:'].includes(url.protocol)) throw invalid
    if (url.origin !== location.origin && !platform.windowOrigins?.includes(url.origin)) throw denied
    return url
  }
  host.web_window_open_window = operation(reader => {
    const destination = windowDestination(reader.text())
    const popup = reader.flag()
    const peer = window.open(destination.href, '_blank', popup ? 'popup' : '')
    if (!peer || peer.closed) return unavailable
    const id = openedWindows.add({ peer, ports: new Set() })
    if (id < 0) {
      peer.close()
      return id
    }
    return [unsigned(id)]
  })
  function managedWindow(reader) {
    const entry = openedWindows.get(reader.number())
    if (!entry) throw closed
    return entry
  }
  host.web_window_window_closed = operation(reader => [unsigned(+managedWindow(reader).peer.closed)])
  host.web_window_focus_window = operation(reader => {
    const { peer } = managedWindow(reader)
    if (peer.closed) return closed
    peer.focus()
    return 0
  })
  host.web_window_close_window = operation(reader => {
    openedWindows.close(reader.number())
    return 0
  })
  function windowEndpoint(reader) {
    switch (reader.number()) {
      case $$browserWindowTarget.Opened$$: return managedWindow(reader)
      case $$browserWindowTarget.Opener$$: return { peer: window.opener }
      case $$browserWindowTarget.Parent$$: return { peer: window.parent }
      case $$browserWindowTarget.Frame$$: {
        const name = reader.text()
        if (!platform.frames || !Object.hasOwn(platform.frames, name)) throw denied
        const frame = platform.frames[name]
        if (!(frame instanceof HTMLIFrameElement) || frame.ownerDocument !== document) throw invalid
        return { peer: frame.contentWindow }
      }
      default: throw invalid
    }
  }
  host.web_window_window_port = operation(reader => {
    if (!globalThis.window) return unsupported
    const { peer, ports: owner } = windowEndpoint(reader)
    const origin = reader.text(), text = reader.flag()
    if (origin === '*' || !origin || origin !== windowDestination(origin).origin) return invalid
    if (!peer || peer === window || peer.closed) return unavailable
    const controller = new AbortController()
    const endpoint = new EventTarget()
    endpoint.postMessage = bytes => {
      if (peer.closed) throw closed
      peer.postMessage(text ? decodeText.decode(bytes) : bytes, origin)
    }
    const id = registerPort(endpoint, () => controller.abort(), false, owner)
    try {
      const options = { signal: controller.signal }
      function matches(event) {
        return event.source === peer && event.origin === origin
      }
      window.addEventListener('messageerror', event => {
        if (matches(event)) ports.get(id).queue.stop(invalid)
      }, options)
      window.addEventListener('message', event => {
        if (!matches(event)) return
        let data = event.data
        if (text) {
          if (typeof data !== 'string') return
          if (data.length > messageLimit) return ports.get(id).queue.stop(tooLarge)
          data = utf8.encode(data)
        } else if (!(data instanceof Uint8Array || data instanceof ArrayBuffer)) return
        endpoint.dispatchEvent(new MessageEvent('message', { data }))
      }, options)
      return [unsigned(id)]
    } catch (error) {
      ports.close(id)
      throw error
    }
  })
