  host.web_async_files_open_sync_file = fileOperation(async (reader, request) => {
    if (!globalThis.FileSystemFileHandle?.prototype.createSyncAccessHandle) return unsupported
    const name = entryComponent(reader), create = reader.flag()
    const directory = await privateDirectory(request, create)
    const handle = await directory.getFileHandle(name, { create })
    if (request.stopped) return closed
    const file = await handle.createSyncAccessHandle()
    const id = request.stopped ? closed : syncFiles.add(file)
    if (id < 0) { file.close(); return id }
    return [unsigned(id)]
  })
