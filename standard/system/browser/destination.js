  async function openDestination(request, choose, options) {
    const entry = {}
    const id = destinations.add(entry)
    if (id < 0) return id
    request.cancelWith(() => destinations.close(id, closed))
    try {
      const file = await choose()
      if (request.stopped) return closed
      const writer = await file.createWritable(options)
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
  }
