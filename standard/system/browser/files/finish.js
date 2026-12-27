  host.web_async_save_finish = suspendOperation(async (request, id) => {
    id >>>= 0
    const entry = destinations.get(id)
    if (!entry?.writer) return closed
    if (entry.pending || entry.committing) return busy
    entry.committing = true
    request.cancelWith(() => destinations.close(id, closed))
    try {
      await entry.writer.close()
      destinations.close(id, 0)
      return 0
    } catch (error) {
      destinations.close(id, closed)
      throw error
    }
  })
