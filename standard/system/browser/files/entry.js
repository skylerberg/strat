  function entryComponent(reader) {
    const name = reader.text()
    if (!name || name === '.' || name === '..' || /[\\/\0]/.test(name)) throw invalid
    return name
  }
  function fileOperation(run) {
    return pending(async (reader, request) => {
      try { return await run(reader, request) }
      catch (error) {
        if (error?.name === 'NotFoundError') return -15
        if (error?.name === 'TypeMismatchError') return invalid
        if (error?.name === 'InvalidModificationError') return -14
        throw error
      }
    })
  }
