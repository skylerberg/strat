  host.web_async_files_file_blob = fileOperation(async (reader, request) => {
    const file = await fileHandle(reader, 'file').getFile()
    return request.stopped ? closed : registerBlob(file)
  })
