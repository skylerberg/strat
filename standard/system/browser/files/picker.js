  host.web_async_save_begin_download = pending((reader, request) => {
    if (!globalThis.showSaveFilePicker) return unsupported
    const suggestedName = reader.text()
    return openDestination(request, () => globalThis.showSaveFilePicker({ suggestedName }))
  })
