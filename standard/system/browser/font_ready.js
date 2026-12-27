  host.web_async_motion_fonts_ready = suspendOperation(async () => {
    if (!globalThis.document?.fonts) return unsupported
    await document.fonts.ready
    return 0
  })
