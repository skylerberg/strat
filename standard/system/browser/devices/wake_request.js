  host.web_async_device_keep_awake = suspendOperation(async request => {
    if (!globalThis.navigator?.wakeLock) return unsupported
    const lock = await navigator.wakeLock.request('screen')
    if (request.stopped) { await lock.release(); return closed }
    const id = wakeLocks.add(lock)
    if (id < 0) { await lock.release(); return id }
    lock.addEventListener('release', () => wakeLocks.close(id), { once: true })
    return [unsigned(id)]
  })
