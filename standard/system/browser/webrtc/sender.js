  const rtpPriorities = ['very-low', 'low', 'medium', 'high']
  function encodePriority(priority) {
    const index = rtpPriorities.indexOf(priority)
    if (index < 0) throw unsupported
    return [unsigned(index)]
  }
  host.web_link_sender_encodings = operation(reader => {
    const { encodings } = transceiver(reader).sender.getParameters()
    const parts = [unsigned(encodings.length)]
    for (const encoding of encodings) {
      parts.push(...optionalText(encoding.rid), unsigned(+encoding.active), ...optionalNumber(encoding.maxBitrate),
        ...nullable(encoding.maxFramerate, value => [doubles(value)]),
        ...nullable(encoding.scaleResolutionDownBy, value => [doubles(value)]),
        ...nullable(encoding.priority, encodePriority), ...nullable(encoding.networkPriority, encodePriority))
    }
    return parts
  })
  host.web_link_set_sender_streams = operation(reader => {
    const { sender } = transceiver(reader)
    if (!sender.setStreams) return unsupported
    const length = reader.number()
    if (length > 32) return tooLarge
    sender.setStreams(...Array.from({ length }, () => captureStream(reader)))
    return 0
  })
