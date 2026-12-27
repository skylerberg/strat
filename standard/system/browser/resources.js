  function resources(capacity, release) {
    const entries = new Map()
    let next = 1
    function add(entry) {
      if (lifetime.signal.aborted) return closed
      if (entries.size >= capacity || next > 0xffffffff) return overflow
      const id = next++
      entries.set(id, entry)
      return id
    }
    function close(id, reason) {
      const entry = entries.get(id)
      if (!entry) return
      entries.delete(id)
      release(entry, reason, id)
    }
    lifetime.signal.addEventListener('abort', () => {
      const errors = []
      for (const id of entries.keys()) {
        try { close(id, closed) }
        catch (error) { errors.push(error) }
      }
      if (errors.length) throw new AggregateError(errors, 'Browser resource cleanup failed')
    })
    return { add, close, get: id => entries.get(id) }
  }
