  host.web_forms_watch_page = operation(reader => {
    if (!globalThis.document) return unsupported
    const target = reader.flag(), name = reader.text()
    if (!name || name.length > 256) return invalid
    const controller = new AbortController()
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => controller.abort() })
    const id = observations.add({ queue, removals: [] })
    if (id < 0) return id
    const source = target ? document : window
    source.addEventListener(name, event => {
      queue.push([unsigned(3), unsigned(+target), ...field(name), ...pageState(), unsigned(+!!event.persisted)],
        source, name === 'resize' || name === 'scroll', event.target)
    }, { signal: controller.signal, passive: true })
    return [unsigned(id)]
  })
