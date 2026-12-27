  function privateName(reader) {
    const name = reader.text()
    if (!name || name === '.' || name === '..' || /[\\/\0]/.test(name)) throw invalid
    return name
  }
  async function privateDirectory(request, create) {
    if (!storagePrefix) throw unavailable
    const manager = globalThis.navigator?.storage
    if (!manager?.getDirectory) throw unsupported
    const name = 'strat-' + encodeURIComponent(storageNamespace)
    if (name.length > 255) throw tooLarge
    const root = await manager.getDirectory()
    if (request.stopped) throw closed
    const directory = await root.getDirectoryHandle(name, { create })
    if (request.stopped) throw closed
    return directory
  }
  function privateOperation(run) {
    return pending(async (reader, request) => {
      try { return await run(reader, request) }
      catch (error) {
        if (error?.name === 'NotFoundError') return -15
        throw error
      }
    })
  }
