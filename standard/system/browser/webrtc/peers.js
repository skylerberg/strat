  const peers = resources(32, peer => {
    peer.events?.stop(closed)
    peer.controller.abort()
    for (const close of peer.pending) close()
    for (const id of peer.channels) ports.close(id)
    for (const detach of peer.outputs) detach()
    peer.connection.ontrack = null
    peer.connection.close()
  })
  function peerEntry(reader) {
    const peer = peers.get(reader.number())
    if (!peer) throw closed
    return peer
  }
  host.web_rtc_open_peer = operation(reader => {
    const count = reader.number()
    if (count > 16) return tooLarge
    const iceServers = Array.from({ length: count }, () => ({ urls: reader.text() }))
    return openPeer({ iceServers })
  })
  function openPeer(configuration) {
    if (!globalThis.RTCPeerConnection) return unsupported
    const connection = new RTCPeerConnection(configuration)
    const stream = new MediaStream()
    const peer = { connection, stream, channels: new Set(), outputs: new Set(), pending: new Set(), controller: new AbortController() }
    connection.ontrack = event => {
      stream.addTrack(event.track)
      peer.events?.push([unsigned(3), ...field(event.track.id), ...field(event.track.kind)])
    }
    const id = peers.add(peer)
    if (id < 0) { connection.close(); return id }
    return [unsigned(id)]
  }
  function captureStream(reader) {
    const node = mountedElement(reader.number())
    if (!captures.has(node) || !node.srcObject) throw unavailable
    return node.srcObject
  }
  host.web_rtc_publish_tracks = operation(reader => {
    const peer = peerEntry(reader), stream = captureStream(reader)
    for (const track of stream.getTracks()) peer.connection.addTrack(track, stream)
    return 0
  })
  host.web_rtc_attach_remote = operation(reader => {
    const peer = peerEntry(reader), node = mountedElement(reader.number())
    if (!(node instanceof HTMLMediaElement)) return invalid
    if (node.srcObject) return busy
    node.srcObject = peer.stream
    function detach() {
      if (node.srcObject === peer.stream) node.srcObject = null
      peer.outputs.delete(detach)
      remove()
    }
    const remove = onRemoval(node, detach)
    peer.outputs.add(detach)
    return 0
  })
  host.web_rtc_data_channel = operation(reader => {
    const peer = peerEntry(reader), label = reader.text(), channel = reader.number()
    if (channel >= 65535) return invalid
    const endpoint = peer.connection.createDataChannel(label, { negotiated: true, id: channel })
    return [unsigned(peerChannel(peer, endpoint))]
  })
  function peerChannel(peer, endpoint) {
    endpoint.binaryType = 'arraybuffer'
    const id = registerPort(endpoint, () => endpoint.close(), false, peer.channels)
    for (const name of ['open', 'closing', 'close', 'bufferedamountlow']) {
      endpoint.addEventListener(name, () => peer.events?.push([unsigned(5), unsigned(id), ...field(name)]), { signal: peer.controller.signal })
    }
    return id
  }
  host.web_rtc_close_peer = operation(reader => { peers.close(reader.number()); return 0 })
