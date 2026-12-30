  function shutTransport(state) {
    if (state.ended) return
    state.ended = true
    for (const release of state.groups) release()
    for (const close of state.streams) close()
    state.streams.clear()
  }
  const transports = resources(16, state => {
    if (!state.ended) state.transport.close()
    shutTransport(state)
  })
  function transportState(reader) {
    const state = transports.get(reader.number())
    if (!state || state.ended) throw closed
    return state
  }
  host.web_network_close_transport = operation(reader => { transports.close(reader.number()); return 0 })
  host.web_wt_end_transport = operation(reader => {
    const state = transportState(reader)
    const closeCode = reader.number(), reason = reader.text()
    if (utf8.encode(reason).length > 1024) return invalid
    state.transport.close({ closeCode, reason })
    shutTransport(state)
    return 0
  })
  host.web_wt_transport_info = operation(reader => {
    const { transport } = transportState(reader)
    return [...field(transport.protocol ?? ''), ...field(transport.reliability ?? ''),
      ...field(transport.congestionControl ?? ''), unsigned(transport.datagrams.maxDatagramSize)]
  })
