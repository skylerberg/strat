  host.web_async_body_read = runtime.suspend(async (id, maximum) => {
    id >>>= 0
    const entry = bodies.get(id)
    if (!entry) return closed
    if (entry.reading) return busy
    const task = active
    entry.reading = true
    task.cancel = () => bodies.close(id, -3)
    try {
      const chunk = entry.tail ?? await entry.body.next(entry.idle)
      if (entry.body.failure !== undefined) throw entry.body.failure
      clearTail(entry)
      if (!chunk) {
        bodies.close(id, 0)
        return 0
      }
      const count = Math.min(chunk.length, maximum >>> 0, 65536)
      if (count < chunk.length) {
        const tail = chunk.subarray(count)
        const available = Math.min(availableBytes, 16777216 - retainedBytes)
        if (tail.length > available) throw -2
        entry.tail = tail.buffer.byteLength > Math.min(available, 2 * tail.length) ? tail.slice() : tail
        retainedBytes += entry.tail.buffer.byteLength
        availableBytes -= entry.tail.buffer.byteLength
      }
      task.cancel = undefined
      return supply(task, [chunk.subarray(0, count)])
    } catch (error) {
      const code = entry.body.failure ?? (typeof error === 'number' ? error : entry.ioError)
      bodies.close(id, code)
      return code
    } finally {
      entry.reading = false
    }
  }, -3)
