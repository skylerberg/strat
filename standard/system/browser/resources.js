  function resources(capacity, release) {
    const entries = new Map()
    let next = 1
    function add(entry) {
      if (entries.size >= capacity || next > 0xffffffff) return overflow
      const id = next++
      entries.set(id, entry)
      return id
    }
    function close(id, reason) {
      const entry = entries.get(id)
      if (!entry) return
      entries.delete(id)
      release(entry, reason)
    }
    lifetime.signal.addEventListener('abort', () => {
      for (const id of entries.keys()) close(id, closed)
    })
    return { add, close, get: id => entries.get(id) }
  }
