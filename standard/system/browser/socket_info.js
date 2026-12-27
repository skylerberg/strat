  host.web_network_socket_info = operation(reader => {
    const state = sockets.get(reader.number())
    if (!state) return closed
    const socket = state.socket
    return [...field(socket.protocol), ...field(socket.extensions), unsigned(socket.bufferedAmount)]
  })
