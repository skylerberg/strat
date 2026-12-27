  host.web_async_opfs_private_files = privateOperation(async (reader, request) => {
    const limit = reader.number()
    const names = []
    let directory
    try { directory = await privateDirectory(request, false) }
    catch (error) {
      if (error?.name === 'NotFoundError') return [unsigned(0)]
      throw error
    }
    for await (const handle of directory.values()) {
      if (request.stopped) return closed
      if (handle.kind !== 'file') continue
      if (names.length >= Math.min(limit, 1024)) return tooLarge
      names.push(handle.name)
    }
    return [unsigned(names.length), ...names.sort().flatMap(field)]
  })
