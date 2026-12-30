  const syncFiles = resources(32, file => file.close())
  function syncFile(reader) {
    const file = syncFiles.get(reader.number())
    if (!file) throw closed
    return file
  }
  function syncOffset(reader) {
    return reader.flag() ? { at: reader.offset() } : {}
  }
  host.web_files_read_sync_file = operation(reader => {
    const file = syncFile(reader), options = syncOffset(reader)
    const bytes = new Uint8Array(Math.min(reader.number(), 65536))
    return field(bytes.subarray(0, file.read(bytes, options)))
  })
  host.web_files_write_sync_file = operation(reader => {
    const file = syncFile(reader), options = syncOffset(reader)
    return [unsigned(file.write(reader.payload.subarray(0, 65536), options))]
  })
  host.web_files_sync_file_size = operation(reader => {
    const size = syncFile(reader).getSize()
    return Number.isSafeInteger(size) ? [unsigned(size)] : tooLarge
  })
  host.web_files_truncate_sync_file = operation(reader => {
    syncFile(reader).truncate(reader.offset())
    return 0
  })
  host.web_files_flush_sync_file = operation(reader => {
    syncFile(reader).flush()
    return 0
  })
  host.web_files_close_sync_file = operation(reader => {
    syncFiles.close(reader.number())
    return 0
  })
