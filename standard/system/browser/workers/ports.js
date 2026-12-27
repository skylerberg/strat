  const ports = resources(128, (entry, reason, id) => {
    entry.owner?.delete(id)
    entry.queue.stop(closed)
  })
  const transfers = resources(64, entry => { availableBytes += entry.size })
  const messageLimit = 1048576
  function registerPort(port, release, transferable = true, owner) {
    const controller = new AbortController()
    const queue = inbox(messageLimit + 4, {
      notify: platform.onEvents,
      onEnd: () => ports.close(id),
      detach() {
        controller.abort()
        release()
      }
    })
    const id = ports.add({ port, queue, transferable, owner })
    if (id < 0) {
      release()
      throw id
    }
    owner?.add(id)
    try {
      const options = { signal: controller.signal }
      port.addEventListener('message', event => {
        const bytes = event.data instanceof ArrayBuffer ? new Uint8Array(event.data) : event.data
        if (!(bytes instanceof Uint8Array)) return queue.stop(invalid)
        if (bytes.length > messageLimit) return queue.stop(tooLarge)
        queue.push(field(bytes))
      }, options)
      port.addEventListener('messageerror', () => queue.stop(invalid), options)
      port.addEventListener('error', () => queue.stop(unavailable), options)
      port.addEventListener('close', () => queue.finish(closed), options)
      port.start?.()
    } catch (error) {
      ports.close(id)
      throw error
    }
    return id
  }
  host.web_workers_channel = () => {
    if (!globalThis.MessageChannel) return unsupported
    const { port1, port2 } = new MessageChannel()
    let first
    try {
      first = registerPort(port1, () => port1.close())
      const second = registerPort(port2, () => port2.close())
      return supply(active, [unsigned(first), unsigned(second)])
    } catch (error) {
      ports.close(first)
      port2.close()
      return webError(error)
    }
  }
  host.web_workers_broadcast = operation(reader => {
    if (!globalThis.BroadcastChannel) return unsupported
    if (!storagePrefix) return unavailable
    const port = new BroadcastChannel(storagePrefix + reader.text())
    return [unsigned(registerPort(port, () => port.close(), false))]
  })
  host.web_workers_post = (id, address, length) => {
    const entry = ports.get(id >>> 0)
    if (!entry) return closed
    const bytes = view(address, length)
    if (bytes.length > messageLimit) return tooLarge
    try {
      if (typeof entry.port.send === 'function') {
        if (entry.port.readyState !== 'open') return entry.port.readyState === 'connecting' ? busy : closed
        if (bytes.length + entry.port.bufferedAmount > messageLimit) return overflow
        entry.port.send(bytes)
      } else {
        const message = bytes.slice()
        if (entry.transferable) entry.port.postMessage(message, [message.buffer])
        else entry.port.postMessage(message)
      }
      return 0
    } catch (error) { return webError(error) }
  }
  host.web_workers_transfer_buffer = (address, length) => {
    let id
    try {
      const bytes = view(address, length)
      if (bytes.length > messageLimit) return tooLarge
      if (bytes.length > availableBytes) return overflow
      id = transfers.add({ buffer: bytes.slice().buffer, size: bytes.length })
      if (id < 0) return id
      availableBytes -= bytes.length
      return supply(active, [unsigned(id)])
    } catch (error) {
      transfers.close(id)
      return webError(error)
    }
  }
  host.web_workers_transfer = operation(reader => {
    const entry = ports.get(reader.number()), id = reader.number()
    const buffer = transfers.get(id)?.buffer
    if (!entry || !buffer) return closed
    if (!entry.transferable) return unsupported
    entry.port.postMessage(buffer, [buffer])
    transfers.close(id)
    return 0
  })
  host.web_workers_release_buffer = operation(reader => { transfers.close(reader.number()); return 0 })
  host.web_workers_close_port = operation(reader => { ports.close(reader.number()); return 0 })
  host.web_workers_poll_message = (address, length) => {
    const entry = ports.get(input(address, length).number())
    return entry ? entry.queue.poll(active) : closed
  }
