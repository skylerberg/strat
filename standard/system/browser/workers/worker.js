  host.web_workers_start_worker = operation(reader => {
    const url = moduleURL(platform.workers, reader.text()), shared = reader.flag(), name = reader.text()
    const options = { type: 'module', name }
    if (shared) {
      if (!globalThis.SharedWorker) return unsupported
      const worker = new SharedWorker(url, options)
      const id = registerPort(worker.port, () => {
        worker.onerror = null
        worker.port.close()
      })
      worker.onerror = () => ports.get(id)?.queue.stop(unavailable)
      return [unsigned(id)]
    }
    if (!globalThis.Worker) return unsupported
    const worker = new Worker(url, options)
    return [unsigned(registerPort(worker, () => worker.terminate()))]
  })
  let parentId
  host.web_workers_parent_port = () => {
    if (parentId !== undefined) return ports.get(parentId) ? supply(active, [unsigned(parentId)]) : closed
    const port = platform.parentPort ?? (globalThis.DedicatedWorkerGlobalScope && self instanceof DedicatedWorkerGlobalScope ? self : null)
    if (!port) return unsupported
    try {
      parentId = registerPort(port, () => { if (port !== globalThis) port.close() })
      return supply(active, [unsigned(parentId)])
    } catch (error) { return webError(error) }
  }
