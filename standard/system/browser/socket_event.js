  host.web_async_network_socket_event = runtime.suspend(async (address, length) => {
    const state = sockets.get(input(address, length).number())
    return state ? state.queue.wait(active, () => state.end) : closed
  }, -3)
