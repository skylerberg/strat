  host.web_async_opfs_begin = privateOperation((reader, request) => {
    const name = privateName(reader)
    return openDestination(request, async () => {
      const directory = await privateDirectory(request, true)
      return directory.getFileHandle(name, { create: true })
    }, { mode: 'exclusive' })
  })
