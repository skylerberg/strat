  host.web_dom_observe_resize = operation(reader => {
    if (!globalThis.ResizeObserver || !globalThis.ResizeObserverEntry) return unsupported
    const id = reader.number(), node = mountedElement(id), index = reader.number()
    const box = ['content-box', 'border-box', 'device-pixel-content-box'][index]
    const property = ['contentBoxSize', 'borderBoxSize', 'devicePixelContentBoxSize'][index]
    if (!box) return invalid
    if (!(property in ResizeObserverEntry.prototype)) return unsupported
    return observe(node, null, queue => new ResizeObserver(entries => {
      for (const entry of entries) {
        const sizes = entry[property]
        if (!sizes) return queue.stop(unsupported)
        const parts = [unsigned(0), unsigned(id), rectangle(entry.contentRect), unsigned(sizes.length)]
        for (const size of sizes) parts.push(doubles(size.inlineSize, size.blockSize))
        queue.push(parts, node, true)
      }
    }), { box })
  })
