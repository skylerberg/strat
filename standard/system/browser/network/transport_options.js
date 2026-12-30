  const anticipatedUni = 'anticipatedConcurrentIncomingUnidirectionalStreams'
  const anticipatedBi = 'anticipatedConcurrentIncomingBidirectionalStreams'
  function anticipatedLimit(reader) {
    if (!reader.flag()) return null
    const count = reader.number()
    if (count > 65535) throw invalid
    return count
  }
  function incomingLimits(reader) {
    return { [anticipatedUni]: anticipatedLimit(reader), [anticipatedBi]: anticipatedLimit(reader) }
  }
  function transportOptions(reader) {
    const allowPooling = reader.flag(), requireUnreliable = reader.flag()
    function list(read) {
      const count = reader.number()
      if (count > 256) throw tooLarge
      return Array.from({ length: count }, read)
    }
    const headers = list(() => [reader.text(), reader.text()])
    const serverCertificateHashes = list(() => ({ algorithm: reader.text(), value: reader.data().slice() }))
    const congestionControl = ['default', 'throughput', 'low-latency'][reader.number()]
    const limits = incomingLimits(reader)
    const protocols = list(() => reader.text())
    const datagramsReadableType = reader.flag() ? 'bytes' : undefined
    return { allowPooling, requireUnreliable, headers, serverCertificateHashes, congestionControl, ...limits,
      protocols, datagramsReadableType }
  }
  host.web_wt_reliable_only_supported = () => {
    const supported = globalThis.WebTransport?.supportsReliableOnly
    return supported === undefined ? unsupported : supply(active, [unsigned(+supported)])
  }
  host.web_wt_transport_headers = operation(reader => {
    const { responseHeaders } = transportState(reader).transport
    if (responseHeaders === undefined) return unsupported
    return responseHeaders === null ? [unsigned(0)] : [unsigned(1), ...headerFields(responseHeaders)]
  })
  host.web_wt_stream_limits = operation(reader => {
    const { transport } = transportState(reader)
    if (!(anticipatedUni in transport && anticipatedBi in transport)) return unsupported
    const limit = value => value === null ? [unsigned(0)] : [unsigned(1), unsigned(value)]
    return [...limit(transport[anticipatedUni]), ...limit(transport[anticipatedBi])]
  })
  host.web_wt_set_stream_limits = operation(reader => {
    const { transport } = transportState(reader)
    if (!(anticipatedUni in transport && anticipatedBi in transport)) return unsupported
    Object.assign(transport, incomingLimits(reader))
    return 0
  })
