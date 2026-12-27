  host.web_dom_observe_intersection = operation(reader => {
    if (!globalThis.IntersectionObserver) return unsupported
    const id = reader.number(), node = mountedElement(id)
    const root = reader.flag() ? mountedElement(reader.number()) : null
    if (root && (root === node || !root.contains(node))) return invalid
    const rootMargin = reader.text(), count = reader.number()
    if (count > 1024) return tooLarge
    const threshold = Array.from({ length: count }, reader.double)
    if (threshold.some(value => value < 0 || value > 1)) return invalid
    return observe(node, root, queue => new IntersectionObserver(entries => {
      for (const entry of entries) {
        const parts = [unsigned(1), unsigned(id), doubles(entry.time), unsigned(+entry.isIntersecting),
          doubles(entry.intersectionRatio), rectangle(entry.boundingClientRect), rectangle(entry.intersectionRect),
          unsigned(+!!entry.rootBounds)]
        if (entry.rootBounds) parts.push(rectangle(entry.rootBounds))
        queue.push(parts, node, true)
      }
    }, { root, rootMargin, threshold }))
  })
