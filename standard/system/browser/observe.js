  function rectangle(rect) {
    return doubles(rect.x, rect.y, rect.width, rect.height)
  }
  function observe(node, root, create, options) {
    let observer
    const queue = inbox(1048576, {
      notify: platform.onEvents,
      detach: () => observer?.disconnect(),
    })
    const entry = { queue, removals: [] }
    const id = observations.add(entry)
    if (id < 0) return id
    const close = () => observations.close(id)
    try {
      observer = create(queue)
      observer.observe(node, options)
      entry.removals.push(onRemoval(node, close))
      if (root && root !== node) entry.removals.push(onRemoval(root, close))
      return [unsigned(id)]
    } catch (error) {
      close()
      throw error
    }
  }
