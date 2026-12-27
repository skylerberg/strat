  const peripherals = resources(32, entry => {
    for (const close of entry.pending) close()
    entry.queue?.stop(closed)
    Promise.resolve(entry.release()).catch(() => {})
  })
  function peripheral(kind, device, release, request, queue) {
    const id = peripherals.add({ kind, device, release, queue, pending: new Set() })
    if (id < 0) { Promise.resolve(release()).catch(() => {}); throw id }
    request.cancelWith(() => peripherals.close(id))
    return id
  }
  function deviceOperation(kind, run) {
    return pending(async (reader, request) => {
      const id = reader.number(), entry = peripherals.get(id)
      if (!entry) return closed
      if (entry.kind !== kind) return invalid
      entry.pending.add(request.close)
      request.cancelWith(() => peripherals.close(id))
      try { return await run(entry.device, reader) }
      finally { entry.pending.delete(request.close) }
    })
  }
  function deviceFilter(reader) {
    const vendorId = reader.number(), productId = reader.number()
    if (vendorId > 65535 || productId > 65535) throw invalid
    return { filters: [{ vendorId, productId }] }
  }
  function deviceBytes(data) {
    if (data.byteLength > 1048576) throw tooLarge
    return field(new Uint8Array(data.buffer, data.byteOffset, data.byteLength))
  }
  host.web_device_close_device = operation(reader => { peripherals.close(reader.number()); return 0 })
