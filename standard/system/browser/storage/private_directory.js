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
