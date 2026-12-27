  host.web_async_wt_transport_closed = pending(async reader => {
    const state = transports.get(reader.number())
    if (!state) return closed
    try {
      const info = await state.transport.closed
      return [unsigned(info.closeCode), ...field(info.reason)]
    } catch { return -11 }
  })
  host.web_async_wt_transport_draining = pending(async reader => {
    const { transport } = transportState(reader)
    if (!transport.draining) return unsupported
    await transport.draining
    return 0
  })
  host.web_async_wt_transport_stats = pending(async reader => {
    const { transport } = transportState(reader)
    if (!transport.getStats) return unsupported
    const stats = await transport.getStats()
    const counts = [stats.bytesSent, stats.bytesReceived, stats.packetsLost]
    if (!counts.every(Number.isSafeInteger) || !Number.isFinite(stats.smoothedRtt)) return unavailable
    return [...counts.map(unsigned), doubles(stats.smoothedRtt)]
  })
