  host.web_async_dom_fullscreen = pending(async (reader, request) => {
    if (!globalThis.document?.fullscreenEnabled) return unsupported
    if (!reader.flag()) {
      if (!mount || !mount.identities.has(document.fullscreenElement)) return invalid
      await document.exitFullscreen()
    } else {
      const node = pendingElement(request, reader.number())
      await node.requestFullscreen()
      if (document.fullscreenElement === node) {
        if (request.stopped) await document.exitFullscreen()
        else {
          const detach = onRemoval(node, () => {
            document.removeEventListener('fullscreenchange', changed)
            if (document.fullscreenElement === node) document.exitFullscreen().catch(() => {})
          })
          function changed() {
            if (document.fullscreenElement === node) return
            document.removeEventListener('fullscreenchange', changed)
            detach()
          }
          document.addEventListener('fullscreenchange', changed)
        }
      }
    }
    return 0
  })
