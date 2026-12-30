  host.web_link_channel_priority = operation(reader => {
    const priority = channel(reader).priority
    return priority === undefined ? unsupported : field(priority)
  })
  host.web_link_rtp_extensions = operation(reader => {
    const item = transceiver(reader)
    const method = reader.flag() ? 'getNegotiatedHeaderExtensions' : 'getHeaderExtensionsToNegotiate'
    if (!item[method]) return unsupported
    const extensions = item[method]()
    const parts = [unsigned(extensions.length)]
    for (const extension of extensions) {
      const index = trackDirections.indexOf(extension.direction)
      if (index < 0) return unsupported
      parts.push(...field(extension.uri), unsigned(index))
    }
    return parts
  })
  host.web_link_set_rtp_extensions = operation(reader => {
    const item = transceiver(reader)
    if (!item.setHeaderExtensionsToNegotiate) return unsupported
    const length = reader.number()
    if (length > 256) return tooLarge
    const extensions = Array.from({ length }, () => ({ uri: reader.text(), direction: direction(reader) }))
    item.setHeaderExtensionsToNegotiate(extensions)
    return 0
  })
  host.web_link_sctp_info = operation(reader => {
    const { sctp } = peerEntry(reader).connection
    if (sctp === undefined) return unsupported
    return nullable(sctp, value => [...field(value.state), ...field(value.transport.state),
      ...nullable(value.maxMessageSize, size => [doubles(size)]), ...optionalNumber(value.maxChannels)])
  })
  host.web_link_sender_transport_state = operation(reader => {
    const { transport } = transceiver(reader).sender
    if (transport === undefined) return unsupported
    return nullable(transport, value => field(value.state))
  })
  host.web_link_sender_capabilities = operation(reader => {
    if (!globalThis.RTCRtpSender?.getCapabilities) return unsupported
    const capabilities = RTCRtpSender.getCapabilities(reader.flag() ? 'video' : 'audio')
    if (!capabilities) return [unsigned(0)]
    const { codecs, headerExtensions } = capabilities
    const parts = [unsigned(1), unsigned(codecs.length)]
    for (const codec of codecs) {
      parts.push(...field(codec.mimeType), unsigned(codec.clockRate), ...optionalNumber(codec.channels),
        ...optionalText(codec.sdpFmtpLine))
    }
    parts.push(unsigned(headerExtensions.length))
    for (const extension of headerExtensions) parts.push(...field(extension.uri))
    return parts
  })
  host.web_link_sender_tones = operation(reader => {
    const { dtmf } = transceiver(reader).sender
    if (dtmf === undefined) return unsupported
    return nullable(dtmf, value => [unsigned(+value.canInsertDTMF), ...field(value.toneBuffer)])
  })
  host.web_link_insert_tones = operation(reader => {
    const { dtmf } = transceiver(reader).sender
    if (dtmf === undefined) return unsupported
    if (!dtmf) return unavailable
    dtmf.insertDTMF(reader.text(), reader.number(), reader.number())
    return 0
  })
