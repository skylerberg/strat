  host.web_dom_try_next_event = () => {
    if (!mount) return closed
    const parts = mount.queue.take()
    if (typeof parts === 'number') return parts
    return supply(active, parts ? [unsigned(1), ...parts] : [unsigned(0)])
  }
