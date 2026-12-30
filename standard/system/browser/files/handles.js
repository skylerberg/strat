  const fileHandles = resources(1024, () => {})
  function fileHandle(reader, kind) {
    const handle = fileHandles.get(reader.number())
    if (!handle) throw closed
    if (kind && handle.kind !== kind) throw invalid
    return handle
  }
  function entryName(handle) {
    if (handle.kind !== 'file' && handle.kind !== 'directory') throw invalid
    return [unsigned(+(handle.kind === 'directory')), ...field(handle.name)]
  }
  function registerHandle(handle, created) {
    const name = entryName(handle)
    const id = fileHandles.add(handle)
    if (id < 0) throw id
    created?.push(id)
    return [unsigned(id), ...name]
  }
  host.web_files_release_handle = operation(reader => {
    fileHandles.close(reader.number())
    return 0
  })
