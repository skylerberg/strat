  const eventSources = resources(32, queue => queue.stop(closed))
  host.web_network_event_source = operation(reader => {
    if (!globalThis.EventSource) return unsupported
    const url = new URL(reader.text(), location.href), count = reader.number()
    if (!['http:', 'https:'].includes(url.protocol)) return invalid
    if (count > 128) return tooLarge
    const names = new Set(Array.from({ length: count }, reader.text))
    names.add('message')
    const source = new EventSource(url, { withCredentials: reader.flag() })
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => source.close() })
    const id = eventSources.add(queue)
    if (id < 0) { source.close(); return id }
    source.onopen = () => queue.push([unsigned(0)])
    source.onerror = () => {
      if (source.readyState === EventSource.CLOSED) queue.finish(-11)
      else queue.push([unsigned(1)])
    }
    for (const name of names) source.addEventListener(name, event => {
      if (!(event instanceof MessageEvent)) return
      if (event.data.length > 1048576) return queue.stop(overflow)
      queue.push([unsigned(2), ...field(event.type), ...field(event.data), ...field(event.lastEventId)])
    })
    return [unsigned(id)]
  })
  host.web_network_poll_source = (address, length) => {
    const queue = eventSources.get(input(address, length).number())
    return queue ? queue.poll(active) : closed
  }
  host.web_network_close_source = operation(reader => { eventSources.close(reader.number()); return 0 })
