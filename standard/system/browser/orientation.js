  let screenLocked = false
  host.web_device_screen_orientation = () =>
    globalThis.screen?.orientation ? supply(active, field(screen.orientation.type)) : unsupported
  host.web_device_unlock_screen = () => {
    if (!globalThis.screen?.orientation?.unlock) return unsupported
    if (!screenLocked) return 0
    try { screen.orientation.unlock(); screenLocked = false; return 0 }
    catch (error) { return webError(error) }
  }
  lifetime.signal.addEventListener('abort', host.web_device_unlock_screen)
