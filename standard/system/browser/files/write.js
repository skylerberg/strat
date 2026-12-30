  async function withDestination(request, id, perform) {
    const entry = destinations.get(id)
    if (!entry?.writer) return closed
    if (entry.pending || entry.committing) return busy
    entry.pending = request.close
    request.cancelWith(() => destinations.close(id, closed))
    try {
      return await perform(entry.writer)
    } catch (error) {
      entry.pending = undefined
      destinations.close(id, closed)
      throw error
    } finally {
      entry.pending = undefined
    }
  }
  host.web_async_save_write = suspendOperation((request, id, address, size) =>
    withDestination(request, id >>> 0, async writer => {
      const count = Math.min(Number(size), 65536)
      if (count) await writer.write(view(address, count).slice())
      return count
    }))
  function repositionFile(method) {
    return pending((reader, request) => {
      const id = reader.number(), offset = reader.offset()
      return withDestination(request, id, async writer => {
        if (!writer[method]) return unsupported
        await writer[method](offset)
        return 0
      })
    })
  }
  host.web_async_files_seek_file = repositionFile('seek')
  host.web_async_files_truncate_file = repositionFile('truncate')
