  host.web_async_save_begin = pending(async (reader, request) => {
    if (!globalThis.showSaveFilePicker) return unsupported
    const suggestedName = reader.text()
    const entry = {}
    const id = destinations.add(entry)
    if (id < 0) return id
    request.cancelWith(() => destinations.close(id, closed))
    try {
      const file = await globalThis.showSaveFilePicker({ suggestedName })
      if (request.stopped) return closed
      const writer = await file.createWritable()
      if (request.stopped) {
        abandon(writer)
        return closed
      }
      entry.writer = writer
      return [unsigned(id)]
    } catch (error) {
      destinations.close(id, closed)
      throw error
    }
  })
