  host.web_async_wt_receive_datagram = pending(async (reader, request) => {
    const state = transportState(reader)
    return readTransport(state, state.transport.datagrams.readable, request,
      bytes => bytes.length > 1048576 ? tooLarge : [unsigned(1), ...field(bytes)])
  })
  host.web_async_wt_send_datagram = pending(async (reader, request) => {
    const state = transportState(reader)
    const datagrams = state.transport.datagrams, bytes = reader.payload
    if (bytes.length > Math.min(datagrams.maxDatagramSize, 1048576)) return tooLarge
    const sink = state.sink ??= datagrams.writable ?? datagrams.createWritable()
    if (sink.locked) return busy
    const writer = sink.getWriter()
    state.streams.add(request.close)
    try {
      await writer.write(bytes.slice())
      return 0
    } finally {
      state.streams.delete(request.close)
      writer.releaseLock()
    }
  })
