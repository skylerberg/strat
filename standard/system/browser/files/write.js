  host.web_async_save_write = suspendOperation(async (request, id, address, size) => {
    id >>>= 0
    const entry = destinations.get(id)
    if (!entry?.writer) return closed
    if (entry.pending || entry.committing) return busy
    const count = Math.min(Number(size), 65536)
    if (!count) return 0
    const chunk = view(address, count).slice()
    entry.pending = request.close
    request.cancelWith(() => destinations.close(id, closed))
    try {
      await entry.writer.write(chunk)
      return count
    } catch (error) {
      entry.pending = undefined
      destinations.close(id, closed)
      throw error
    } finally {
      entry.pending = undefined
    }
  })
