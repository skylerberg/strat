  host.web_async_wt_create_sender = pending(async (reader, request) => {
    const state = transportState(reader)
    const stream = await state.transport.createUnidirectionalStream()
    return transportHandles(state, request, undefined, stream)
  })
  function acceptStream(bidirectional) {
    return pending(async (reader, request) => {
      const state = transportState(reader)
      const incoming = bidirectional ? state.transport.incomingBidirectionalStreams : state.transport.incomingUnidirectionalStreams
      return readTransport(state, incoming, request, stream => {
        const input = bidirectional ? stream.readable : stream
        return [unsigned(1), ...transportHandles(state, request, input, stream.writable)]
      })
    })
  }
  host.web_async_wt_accept_body = acceptStream(false)
  host.web_async_wt_accept_stream = acceptStream(true)
