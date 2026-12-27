  host.web_async_opfs_remove = privateOperation(async (reader, request) => {
    const name = privateName(reader)
    const directory = await privateDirectory(request, false)
    await directory.removeEntry(name)
    return 0
  })
