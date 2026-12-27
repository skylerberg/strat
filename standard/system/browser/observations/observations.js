  const observations = resources(256, entry => {
    for (const detach of entry.removals) detach()
    entry.queue.stop(closed)
  })
  host.web_dom_observation_close = id => {
    observations.close(id >>> 0)
    return 0
  }
  host.web_dom_observation_poll = id => {
    const entry = observations.get(id >>> 0)
    return entry ? entry.queue.poll(active) : closed
  }
  function subscribeTo(start, owners = []) {
    let detach
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => detach?.() })
    const entry = { queue, removals: [] }
    const id = observations.add(entry)
    if (id < 0) return id
    const close = () => observations.close(id)
    try {
      detach = start(queue)
      for (const node of owners) entry.removals.push(onRemoval(node, close))
      return [unsigned(id)]
    } catch (error) {
      close()
      throw error
    }
  }
