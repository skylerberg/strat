  host.web_dom_watch_media = operation(reader => {
    if (!globalThis.matchMedia) return unsupported
    const query = matchMedia(reader.text())
    return subscribeTo(queue => {
      function changed(event) {
        queue.push([unsigned(9), ...field(event.media), unsigned(+event.matches)])
      }
      query.addEventListener('change', changed)
      return () => query.removeEventListener('change', changed)
    })
  })
