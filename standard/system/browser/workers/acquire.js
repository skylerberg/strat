  host.web_async_workers_acquire_lock = pending((reader, request) => {
    if (!globalThis.navigator?.locks) return unsupported
    if (!storagePrefix) return unavailable
    const name = storagePrefix + reader.text(), mode = reader.flag() ? 'shared' : 'exclusive'
    const controller = new AbortController()
    let id
    request.cancelWith(() => { controller.abort(); locks.close(id) })
    return new Promise((resolve, reject) => {
      navigator.locks.request(name, { mode, signal: controller.signal }, () => {
        if (request.stopped) return
        return new Promise(release => {
          id = locks.add(release)
          if (id < 0) release()
          resolve(id < 0 ? id : [unsigned(id)])
        })
      }).catch(reject)
    })
  })
