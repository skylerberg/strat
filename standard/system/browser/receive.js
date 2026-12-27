  host.web_async_ws_receive = runtime.suspend(async id => {
    id >>>= 0
    const state = sockets.get(id)
    if (!state) return closed
    const status = await state.queue.wait(active)
    if (state.end && (status === 1 || status === state.end)) releaseSocket(id, closed)
    return status
  }, -3)
