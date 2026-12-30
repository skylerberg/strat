  host.web_async_link_set_sender_encodings = signalPeer(async (connection, reader, request, peer) => {
    const { sender } = transceiver(reader, peer)
    const parameters = sender.getParameters()
    if (parameters.encodings.length !== reader.number()) return invalid
    for (const encoding of parameters.encodings) {
      const rid = reader.flag() ? reader.text() : undefined
      if (encoding.rid !== rid) return invalid
      encoding.active = reader.flag()
      for (const key of ['maxBitrate', 'maxFramerate', 'scaleResolutionDownBy']) {
        if (!reader.flag()) delete encoding[key]
        else encoding[key] = key === 'maxBitrate' ? reader.number() : reader.double()
      }
      for (const key of ['priority', 'networkPriority']) {
        if (reader.flag()) encoding[key] = rtpPriorities[reader.number()]
        else delete encoding[key]
      }
      if (encoding.maxFramerate < 0 || encoding.scaleResolutionDownBy < 1) return invalid
    }
    await sender.setParameters(parameters)
    return 0
  })
  host.web_async_link_replace_track = signalPeer(async (connection, reader, request, peer) => {
    const { sender } = transceiver(reader, peer)
    const track = reader.flag() ? captureStream(reader).getTracks()[reader.number()] : null
    if (track === undefined) return invalid
    await sender.replaceTrack(track)
    return 0
  })
