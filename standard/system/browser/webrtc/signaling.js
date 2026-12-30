  function signalPeer(run) {
    return pending(async (reader, request) => {
      const peer = peerEntry(reader)
      peer.pending.add(request.close)
      try { return await run(peer.connection, reader, request, peer) }
      finally { peer.pending.delete(request.close) }
    })
  }
  host.web_async_rtc_remote_description = signalPeer(async (connection, reader) => {
    const type = reader.flag() ? 'answer' : 'offer'
    await connection.setRemoteDescription({ type, sdp: reader.text() })
    return 0
  })
  async function prepareDescription(connection, reader, request) {
    const description = reader.flag() ? await connection.createAnswer() : await connection.createOffer()
    if (request.stopped) return closed
    await connection.setLocalDescription(description)
    if (request.stopped) return closed
    return request.stopped ? closed : field(connection.localDescription.sdp)
  }
  host.web_async_rtc_local_description = signalPeer(async (connection, reader, request) => {
    await prepareDescription(connection, reader, request)
    if (request.stopped) return closed
    if (connection.iceGatheringState !== 'complete') {
      await new Promise(resolve => {
        function finish() {
          connection.removeEventListener('icegatheringstatechange', change)
          resolve()
        }
        function change() { if (connection.iceGatheringState === 'complete') finish() }
        request.cancelWith(finish)
        connection.addEventListener('icegatheringstatechange', change)
      })
    }
    return request.stopped ? closed : field(connection.localDescription.sdp)
  })
