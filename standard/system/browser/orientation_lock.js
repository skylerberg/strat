  host.web_async_device_lock_screen = pending(async (reader, request) => {
    if (!globalThis.screen?.orientation?.lock) return unsupported
    const mode = ['any', 'natural', 'landscape', 'portrait', 'landscape-primary', 'landscape-secondary',
      'portrait-primary', 'portrait-secondary'][reader.number()]
    await screen.orientation.lock(mode)
    screenLocked = true
    if (request.stopped) host.web_device_unlock_screen()
    return 0
  })
