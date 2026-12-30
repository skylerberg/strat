  function nullable(value, encode) {
    return value == null ? [unsigned(0)] : [unsigned(1), ...encode(value)]
  }
  const optionalNumber = value => nullable(value, number => [unsigned(number)])
  const optionalText = value => nullable(value, field)
  function connectionState(connection) {
    return [...field(connection.signalingState), ...field(connection.connectionState),
      ...field(connection.iceConnectionState), ...field(connection.iceGatheringState),
      ...optionalNumber(connection.canTrickleIceCandidates)]
  }
  function peerEvents(peer) {
    if (peer.events) return peer.events
    const queue = peer.events = inbox(1048576, { notify: platform.onEvents })
    const { connection, controller } = peer
    function listen(name, callback) {
      connection.addEventListener(name, callback, { signal: controller.signal })
    }
    for (const name of ['negotiationneeded', 'connectionstatechange', 'iceconnectionstatechange',
      'icegatheringstatechange', 'signalingstatechange']) {
      listen(name, () => queue.push([unsigned(0), ...field(name), ...connectionState(connection)]))
    }
    listen('icecandidate', ({ candidate }) => queue.push([unsigned(1), ...nullable(candidate, ice =>
      [...field(ice.candidate), ...optionalText(ice.sdpMid), ...optionalNumber(ice.sdpMLineIndex), ...optionalText(ice.usernameFragment)])]))
    listen('icecandidateerror', event => queue.push([unsigned(2), unsigned(event.errorCode), ...field(event.errorText)]))
    listen('datachannel', event => {
      try { queue.push([unsigned(4), unsigned(peerChannel(peer, event.channel))]) }
      catch (error) { queue.stop(webError(error)) }
    })
    return queue
  }
  host.web_link_poll_peer = (address, length) => {
    try { return peerEvents(peerEntry(input(address, length))).poll(active) }
    catch (error) { return webError(error) }
  }
  host.web_link_peer_state = operation(reader => connectionState(peerEntry(reader).connection))
  host.web_link_peer_description = operation(reader => {
    const connection = peerEntry(reader).connection
    const slot = ['localDescription', 'currentLocalDescription', 'pendingLocalDescription',
      'remoteDescription', 'currentRemoteDescription', 'pendingRemoteDescription'][reader.number()]
    return nullable(connection[slot], value => [...field(value.type), ...field(value.sdp)])
  })
  host.web_link_restart_ice = operation(reader => { peerEntry(reader).connection.restartIce(); return 0 })
  host.web_link_ice_servers = operation(reader => {
    const urls = peerEntry(reader).connection.getConfiguration().iceServers.flatMap(server => server.urls)
    return [unsigned(urls.length), ...urls.flatMap(field)]
  })
  host.web_link_set_ice_servers = operation(reader => {
    const connection = peerEntry(reader).connection, count = reader.number()
    if (count > 16) return tooLarge
    const configuration = connection.getConfiguration()
    configuration.iceServers = Array.from({ length: count }, () => ({ urls: reader.text() }))
    connection.setConfiguration(configuration)
    return 0
  })
  const trackDirections = ['sendrecv', 'sendonly', 'recvonly', 'inactive']
  function direction(reader) {
    return trackDirections[reader.number()]
  }
  function indexOfTrack(peer, item) {
    if (!peer.ids) { peer.ids = new WeakMap(); peer.nextId = 0 }
    if (!peer.ids.has(item)) {
      if (peer.nextId > 0xffffffff) throw overflow
      peer.ids.set(item, peer.nextId++)
    }
    return peer.ids.get(item)
  }
  function transceiver(reader, peer = peerEntry(reader)) {
    const id = reader.number()
    const item = peer.connection.getTransceivers().find(value => indexOfTrack(peer, value) === id)
    if (!item) throw invalid
    return item
  }
  host.web_link_add_transceiver = operation(reader => {
    const peer = peerEntry(reader)
    const value = peer.connection.addTransceiver(reader.flag() ? 'video' : 'audio', { direction: direction(reader) })
    return [unsigned(indexOfTrack(peer, value))]
  })
  host.web_link_transceivers = operation(reader => {
    const peer = peerEntry(reader), items = peer.connection.getTransceivers()
    const parts = [unsigned(items.length)]
    items.forEach(item => parts.push(unsigned(indexOfTrack(peer, item)), ...optionalText(item.mid), ...field(item.direction),
      ...optionalText(item.currentDirection), ...optionalText(item.sender.track?.id), ...field(item.receiver.track.id)))
    return parts
  })
  host.web_link_set_direction = operation(reader => { transceiver(reader).direction = direction(reader); return 0 })
  host.web_link_stop_transceiver = operation(reader => { transceiver(reader).stop(); return 0 })
  host.web_link_remove_track = operation(reader => {
    const peer = peerEntry(reader)
    peer.connection.removeTrack(transceiver(reader, peer).sender)
    return 0
  })
  host.web_link_set_codecs = operation(reader => {
    const item = transceiver(reader), count = reader.number()
    if (!item.setCodecPreferences || !RTCRtpReceiver.getCapabilities) return unsupported
    if (count > 128) return tooLarge
    const available = RTCRtpReceiver.getCapabilities(item.receiver.track.kind).codecs
    const codecs = []
    for (let i = 0; i < count; i++) {
      const type = reader.text().toLowerCase()
      const matches = available.filter(codec => codec.mimeType.toLowerCase() === type)
      if (!matches.length) return invalid
      codecs.push(...matches)
    }
    item.setCodecPreferences(codecs)
    return 0
  })
  host.web_link_create_channel = operation(reader => {
    const peer = peerEntry(reader), label = reader.text(), protocol = reader.text(), ordered = reader.flag()
    const maxPacketLifeTime = reader.flag() ? reader.number() : undefined
    const maxRetransmits = reader.flag() ? reader.number() : undefined
    const endpoint = peer.connection.createDataChannel(label, { protocol, ordered, maxPacketLifeTime, maxRetransmits })
    return [unsigned(peerChannel(peer, endpoint))]
  })
  function channel(reader) {
    const port = ports.get(reader.number())?.port
    if (!port || !(port instanceof RTCDataChannel)) throw closed
    return port
  }
  host.web_link_channel_info = operation(reader => {
    const port = channel(reader)
    return [...field(port.label), ...field(port.protocol), ...field(port.readyState), unsigned(+port.ordered),
      unsigned(+port.negotiated), ...optionalNumber(port.id), ...optionalNumber(port.maxPacketLifeTime),
      ...optionalNumber(port.maxRetransmits), unsigned(port.bufferedAmount), unsigned(port.bufferedAmountLowThreshold)]
  })
  host.web_link_set_buffer_threshold = operation(reader => {
    channel(reader).bufferedAmountLowThreshold = reader.number()
    return 0
  })
