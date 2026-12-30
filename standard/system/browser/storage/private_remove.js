  host.web_async_opfs_remove_private_file = fileOperation(async (reader, request) => {
    const name = entryComponent(reader)
    const directory = await privateDirectory(request, false)
    await directory.removeEntry(name)
    return 0
  })
