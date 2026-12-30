  host.web_async_link_next_peer = runtime.suspend(async (address, length) => {
    try { return peerEvents(peerEntry(input(address, length))).wait(active) }
    catch (error) { return webError(error) }
  }, -3)
  host.web_async_link_begin_description = signalPeer(prepareDescription)
  host.web_async_link_add_candidate = signalPeer(async (connection, reader) => {
    const candidate = reader.flag() ? {
      candidate: reader.text(),
      sdpMid: reader.flag() ? reader.text() : null,
      sdpMLineIndex: reader.flag() ? reader.number() : null,
      usernameFragment: reader.flag() ? reader.text() : null,
    } : null
    await connection.addIceCandidate(candidate)
    return 0
  })
  host.web_async_link_peer_stats = signalPeer(connection => rtcStats(connection))
  host.web_async_link_sender_stats = signalPeer((connection, reader, request, peer) =>
    rtcStats(transceiver(reader, peer).sender))
  async function rtcStats(source) {
    const stats = await source.getStats()
    if (stats.size > 2048) return tooLarge
    const parts = [unsigned(stats.size)]
    let bytes = 0
    for (const report of stats.values()) {
      const data = utf8.encode(JSON.stringify(report))
      bytes += data.length
      if (bytes > 4194304) return tooLarge
      parts.push(...field(report.id), ...field(report.type), doubles(report.timestamp), ...field(data))
    }
    return parts
  }
