  function pending(run) {
    return suspendOperation((request, address, length) => run(input(address, length), request))
  }
  function suspendOperation(run) {
    return runtime.suspend((...args) => new Promise(resolve => {
      const task = active
      let done = false, detach, cancel
      function finish(parts) {
        if (done) return
        done = true
        detach?.()
        task.cancel = undefined
        resolve(supply(task, parts))
      }
      function stop(code) {
        if (done) return
        finish(code)
        cancel?.()
      }
      task.cancel = () => stop(-3)
      const request = {
        close: () => stop(closed),
        get stopped() { return done },
        cancelWith(action) { cancel = action },
        element(id) {
          const node = mountedElement(id)
          detach = onRemoval(node, () => stop(closed))
          return node
        }
      }
      try {
        Promise.resolve(run(request, ...args)).then(finish, error => finish(webError(error)))
      } catch (error) {
        finish(webError(error))
      }
    }), -3)
  }
  async function blobBytes(blob, limit) {
    if (blob.size > limit || blob.size > 0x7ffffff0) throw tooLarge
    return field(new Uint8Array(await blob.arrayBuffer()))
  }
