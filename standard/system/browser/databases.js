  const databases = resources(16, entry => {
    for (const cancel of entry.pending) cancel()
    entry.database?.close()
  })
  host.web_idb_close = id => {
    databases.close(id >>> 0)
    return 0
  }
