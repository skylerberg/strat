  const captures = new WeakMap()
  host.web_dom_stop_capture = operation(reader => {
    const element = mountedElement(reader.number())
    const release = captures.get(element)
    if (!release) return closed
    release()
    return 0
  })
