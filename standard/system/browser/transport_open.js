  host.web_async_network_open_transport = pending(async (reader, request) => {
    if (!globalThis.WebTransport) return unsupported
    const url = new URL(reader.text())
    if (url.protocol !== 'https:') return invalid
    const transport = new WebTransport(url)
    const id = transports.add({ transport, streams: new Set() })
    if (id < 0) { transport.close(); return id }
    const close = () => transports.close(id)
    transport.closed.then(close, close)
    request.cancelWith(close)
    try {
      await transport.ready
      return transports.get(id) ? [unsigned(id)] : closed
    } catch { close(); return -11 }
  })
  host.web_async_network_transport_stream = pending(async (reader, request) => {
    const id = reader.number(), state = transports.get(id)
    if (!state) return closed
    const stream = await state.transport.createBidirectionalStream()
    const writer = stream.writable.getWriter()
    if (request.stopped || !transports.get(id)) {
      abandon(writer)
      stream.readable.cancel().catch(() => {})
      return closed
    }
    const entry = { reading: false, ioError: -11 }
    const bodyId = bodies.add(entry)
    if (bodyId < 0) {
      abandon(writer)
      stream.readable.cancel().catch(() => {})
      return bodyId
    }
    const destination = destinations.add({ writer })
    const endRead = () => bodies.close(bodyId, closed)
    const endWrite = () => destinations.close(destination, closed)
    entry.body = readable(undefined, undefined, () => { clearTail(entry); state.streams.delete(endRead) })
    entry.body.attach(stream.readable)
    if (destination < 0) { abandon(writer); endRead(); return destination }
    state.streams.add(endRead)
    state.streams.add(endWrite)
    writer.closed.finally(() => state.streams.delete(endWrite)).catch(() => {})
    return [unsigned(bodyId), unsigned(destination)]
  })
