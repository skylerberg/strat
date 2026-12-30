  const watchedLocks = new WeakSet()
  function releaseLockOnRemoval(node) {
    if (watchedLocks.has(node)) return
    watchedLocks.add(node)
    const detach = onRemoval(node, () => {
      stop()
      if (lockedElement() === node) document.exitPointerLock()
    })
    function stop() {
      document.removeEventListener('pointerlockchange', changed)
      watchedLocks.delete(node)
      detach()
    }
    function changed() {
      if (lockedElement() !== node) stop()
    }
    document.addEventListener('pointerlockchange', changed)
  }
  host.web_async_dom_pointer_lock = pending(async (reader, request) => {
    if (!globalThis.document?.exitPointerLock) return unsupported
    if (!reader.flag()) {
      if (!mount || !mount.identities.has(lockedElement())) return invalid
      document.exitPointerLock()
      return 0
    }
    const node = pendingElement(request, reader.number())
    if (!node.requestPointerLock) return unsupported
    const unadjustedMovement = reader.flag()
    const pendingLock = node.requestPointerLock({ unadjustedMovement })
    if (pendingLock) await pendingLock
    else if (lockedElement() !== node) {
      await new Promise((resolve, reject) => {
        function changed() {
          document.removeEventListener('pointerlockchange', changed)
          document.removeEventListener('pointerlockerror', changed)
          if (lockedElement() === node) resolve()
          else reject(denied)
        }
        document.addEventListener('pointerlockchange', changed)
        document.addEventListener('pointerlockerror', changed)
      })
    }
    if (lockedElement() !== node) return unavailable
    if (request.stopped) document.exitPointerLock()
    else releaseLockOnRemoval(node)
    return 0
  })
