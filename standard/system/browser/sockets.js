  const sockets = resources(64, state => state.queue?.stop(closed))
  host.web_ws_send = (address, length) => {
    const reader = input(address, length)
    const state = sockets.get(reader.number())
    if (!state || state.socket.readyState !== WebSocket.OPEN) return closed
    const binary = reader.flag()
    const bytes = reader.data()
    if (bytes.length > state.limit) return -2
    if (state.socket.bufferedAmount + bytes.length > state.capacity) return overflow
    try {
      state.socket.send(binary ? bytes : decodeText.decode(bytes))
      return 0
    } catch { return unavailable }
  }
  host.web_ws_close = (address, length) => {
    const reader = input(address, length)
    const id = reader.number(), code = reader.number(), reason = reader.text()
    if ((code !== 1000 && (code < 3000 || code > 4999)) || utf8.encode(reason).length > 123) return invalid
    const state = sockets.get(id)
    if (!state) return closed
    state.closeCode = code
    state.closeReason = reason
    sockets.close(id)
    return 0
  }
