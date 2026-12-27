  host.web_async_opfs_remove_private_file = privateOperation(async (reader, request) => {
    const name = privateName(reader)
    const directory = await privateDirectory(request, false)
    await directory.removeEntry(name)
    return 0
  })
