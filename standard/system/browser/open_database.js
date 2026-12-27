  host.web_async_idb_open_database = pending((reader, request) => {
    if (!storagePrefix) return unavailable
    if (!globalThis.indexedDB) return unsupported
    const name = reader.text()
    if (!name || utf8.encode(name).length > 1024) return invalid
    const entry = { pending: new Set() }
    const id = databases.add(entry)
    if (id < 0) return id
    const close = () => databases.close(id)
    request.cancelWith(close)
    return new Promise(resolve => {
      let opening
      function fail(code) {
        close()
        resolve(code)
      }
      try { opening = indexedDB.open(storagePrefix + name, 1) }
      catch (error) { return fail(webError(error)) }
      opening.onblocked = () => fail(busy)
      opening.onerror = () => fail(webError(opening.error))
      opening.onupgradeneeded = () => {
        if (!databases.get(id)) return opening.transaction.abort()
        opening.result.createObjectStore('records')
      }
      opening.onsuccess = () => {
        const database = opening.result
        if (!databases.get(id)) return database.close()
        entry.database = database
        database.onversionchange = database.onclose = close
        resolve([unsigned(id)])
      }
    })
  })
