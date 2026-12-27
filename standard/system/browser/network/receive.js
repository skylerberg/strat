  host.web_async_ws_receive = runtime.suspend(async id => {
    const state = sockets.get(id >>> 0)
    return state ? state.queue.wait(active) : closed
  }, -3)
