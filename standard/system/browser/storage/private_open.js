  host.web_async_opfs_open_private_file = fileOperation(async (reader, request) => {
    const name = entryComponent(reader)
    const directory = await privateDirectory(request, false)
    const handle = await directory.getFileHandle(name)
    if (request.stopped) return closed
    const file = await handle.getFile()
    return request.stopped ? closed : registerBlob(file)
  })
