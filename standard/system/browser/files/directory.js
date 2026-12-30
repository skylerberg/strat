  host.web_async_files_directory_entries = fileOperation(async (reader, request) => {
    const directory = fileHandle(reader, 'directory')
    const limit = Math.min(reader.number(), 65536)
    const entries = []
    let count = 0
    for await (const child of directory.values()) {
      if (request.stopped) return closed
      if (count === limit) return tooLarge
      entries.push(...entryName(child))
      count++
    }
    return [unsigned(count), ...entries]
  })
  host.web_async_files_child_handle = fileOperation(async (reader, request) => {
    const directory = fileHandle(reader, 'directory')
    const kind = reader.flag(), name = entryComponent(reader), create = reader.flag()
    const child = await (kind ? directory.getDirectoryHandle(name, { create }) : directory.getFileHandle(name, { create }))
    return request.stopped ? closed : registerHandle(child)
  })
  host.web_async_files_remove_entry = fileOperation(async reader => {
    const directory = fileHandle(reader, 'directory')
    await directory.removeEntry(entryComponent(reader), { recursive: reader.flag() })
    return 0
  })
  host.web_async_files_resolve_entry = fileOperation(async reader => {
    const directory = fileHandle(reader, 'directory')
    const path = await directory.resolve(fileHandle(reader))
    return path === null ? [unsigned(0)] : [unsigned(1), unsigned(path.length), ...path.flatMap(field)]
  })
  host.web_async_files_same_entry = fileOperation(async reader => {
    const first = fileHandle(reader)
    return [unsigned(+await first.isSameEntry(fileHandle(reader)))]
  })
