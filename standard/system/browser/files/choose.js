  function pickerLocation(reader) {
    const id = reader.flag() ? reader.text() : undefined
    const startIn = reader.flag() ? (reader.flag() ? fileHandle(reader) : reader.text()) : undefined
    return { id, startIn }
  }
  function pickerOptions(reader) {
    const location = pickerLocation(reader)
    function list(read) {
      const count = reader.number()
      if (count > 256) throw tooLarge
      return Array.from({ length: count }, read)
    }
    const types = list(() => ({
      description: reader.text(),
      accept: Object.fromEntries(list(() => [reader.text(), list(reader.text)]))
    }))
    return { ...location, types, excludeAcceptAllOption: reader.flag() }
  }
  host.web_async_files_pick_save_file = pending(async (reader, request) => {
    if (!globalThis.showSaveFilePicker) return unsupported
    const options = pickerOptions(reader)
    const suggestedName = reader.flag() ? reader.text() : undefined
    const file = await globalThis.showSaveFilePicker({ ...options, suggestedName })
    return request.stopped ? closed : registerHandle(file)
  })
  host.web_async_files_pick_files = pending(async (reader, request) => {
    if (!globalThis.showOpenFilePicker) return unsupported
    const handles = await globalThis.showOpenFilePicker({ ...pickerOptions(reader), multiple: reader.flag() })
    if (request.stopped) return closed
    const parts = [unsigned(handles.length)]
    const created = []
    try {
      for (const handle of handles) parts.push(...registerHandle(handle, created))
      return parts
    } catch (error) {
      for (const id of created) fileHandles.close(id)
      throw error
    }
  })
  host.web_async_files_pick_directory = pending(async (reader, request) => {
    if (!globalThis.showDirectoryPicker) return unsupported
    const directory = await globalThis.showDirectoryPicker({ ...pickerLocation(reader), ...fileAccess(reader) })
    return request.stopped ? closed : registerHandle(directory)
  })
