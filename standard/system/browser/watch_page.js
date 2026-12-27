  host.web_forms_watch_page = operation(reader => {
    if (!globalThis.document) return unsupported
    const target = reader.flag(), name = reader.text()
    if (!name || name.length > 256) return invalid
    return subscribeTo(queue => {
      const controller = new AbortController()
      const source = target ? document : window
      source.addEventListener(name, event => {
        queue.push([unsigned(3), unsigned(+target), ...field(name), ...pageState(), unsigned(+!!event.persisted)],
          source, name === 'resize' || name === 'scroll', event.target)
      }, { signal: controller.signal, passive: true })
      return () => controller.abort()
    })
  })
