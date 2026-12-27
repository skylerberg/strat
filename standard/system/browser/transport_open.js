  host.web_async_network_open_transport = pending(async (reader, request) => {
    if (!globalThis.WebTransport) return unsupported
    const url = new URL(reader.text())
    if (url.protocol !== 'https:') return invalid
    const transport = new WebTransport(url)
    const state = { transport, streams: new Set() }
    const id = transports.add(state)
    if (id < 0) { transport.close(); return id }
    const close = () => transports.close(id)
    transport.closed.then(() => shutTransport(state), () => shutTransport(state))
    request.cancelWith(close)
    try {
      await transport.ready
      if (state.ended) { close(); return closed }
      return [unsigned(id)]
    } catch { close(); return -11 }
  })
  function transportHandles(state, request, input, output) {
    const writer = output?.getWriter()
    const entry = { reading: false, ioError: -11 }
    const bodyId = input ? bodies.add(entry) : undefined
    if (input && bodyId < 0) {
      input.cancel().catch(() => {})
      if (writer) abandon(writer)
      throw bodyId
    }
    const endRead = () => { if (bodyId !== undefined) bodies.close(bodyId, closed) }
    if (input) {
      entry.body = readable(undefined, undefined, () => { clearTail(entry); state.streams.delete(endRead) })
      entry.body.attach(input)
      state.streams.add(endRead)
    }
    const destination = writer ? destinations.add({ writer }) : undefined
    const endWrite = () => destinations.close(destination, closed)
    if (writer) {
      if (destination < 0) { abandon(writer); endRead(); throw destination }
      state.streams.add(endWrite)
      writer.closed.then(() => state.streams.delete(endWrite), endWrite)
    }
    if (request.stopped || state.ended) { endRead(); endWrite(); throw closed }
    return [bodyId, destination].filter(value => value !== undefined).map(unsigned)
  }
  host.web_async_network_transport_stream = pending(async (reader, request) => {
    const state = transportState(reader)
    const stream = await state.transport.createBidirectionalStream()
    return transportHandles(state, request, stream.readable, stream.writable)
  })
