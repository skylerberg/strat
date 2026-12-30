  function fileAccess(reader) {
    return { mode: reader.flag() ? 'readwrite' : 'read' }
  }
  function filePermission(method) {
    return pending(async reader => {
      const handle = fileHandle(reader)
      if (!handle[method]) return unsupported
      const state = await handle[method](fileAccess(reader))
      return [unsigned(state === 'granted' ? 0 : state === 'prompt' ? 1 : 2)]
    })
  }
  host.web_async_files_file_permission = filePermission('queryPermission')
  host.web_async_files_request_file_permission = filePermission('requestPermission')
