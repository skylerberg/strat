  host.web_async_files_begin_file_write = fileOperation((reader, request) => {
    const handle = fileHandle(reader, 'file')
    return openDestination(request, () => handle, { keepExistingData: reader.flag() })
  })
