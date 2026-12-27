  let retainedBytes = 0
  function clearTail(entry) {
    if (!entry.tail) return
    retainedBytes -= entry.tail.buffer.byteLength
    availableBytes += entry.tail.buffer.byteLength
    entry.tail = undefined
  }
  const bodies = resources(32, (entry, reason) => entry.body.stop(reason))
  host.web_body_close = id => {
    bodies.close(id >>> 0, closed)
    return 0
  }
