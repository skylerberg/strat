  host.web_async_opfs_begin_private_file = fileOperation((reader, request) => {
    const name = entryComponent(reader)
    return openDestination(request, async () => {
      const directory = await privateDirectory(request, true)
      return directory.getFileHandle(name, { create: true })
    }, { mode: 'exclusive' })
  })
