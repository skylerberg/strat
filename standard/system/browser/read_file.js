  host.web_async_dom_read_file = pending((reader, request) => {
    const files = selection(request.element(reader.number()), reader)
    const file = files[reader.number()]
    return file ? blobBytes(file, reader.number()) : invalid
  })
