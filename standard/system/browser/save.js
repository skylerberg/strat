  function abandon(writer) {
    try { writer.abort().catch(() => {}) } catch {}
  }
  const destinations = resources(16, (entry, reason) => {
    if (reason && entry.writer) abandon(entry.writer)
    entry.pending?.()
  })
  host.web_save_abort = id => {
    id >>>= 0
    if (destinations.get(id)?.committing) return busy
    destinations.close(id, closed)
    return 0
  }
