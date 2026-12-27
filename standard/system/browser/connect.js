  async function connect(address, length, external) {
    if (!globalThis.WebSocket || !globalThis.location) return unsupported
    const reader = input(address, length)
    const url = reader.text(), count = reader.number()
    if (count > 128) return -2
    const protocols = Array.from({ length: count }, reader.text)
    const limit = reader.number(), timeout = reader.number()
    if (!limit || limit > 16777216 || timeout > 0x7fffffff) return invalid
    const capacity = Math.max(1048576, limit + 8)
    const state = { limit, capacity }
    const id = sockets.add(state)
    if (id < 0) return id
    let socket
    try {
      const target = new URL(url, location.href)
      if (target.protocol === 'http:') target.protocol = 'ws:'
      if (target.protocol === 'https:') target.protocol = 'wss:'
      const local = target.host === location.host && target.protocol === (location.protocol === 'https:' ? 'wss:' : 'ws:')
      if (!local && !(external && target.protocol === 'wss:')) throw invalid
      socket = state.socket = new WebSocket(target, protocols)
    } catch {
      sockets.close(id)
      return invalid
    }
    const task = active
    const queue = state.queue = inbox(capacity, {
      detach() {
        socket.onopen = socket.onmessage = socket.onclose = null
        if (socket.readyState !== WebSocket.CLOSED) socket.close(state.closeCode ?? 1000, state.closeReason ?? '')
      },
      onEnd: () => sockets.close(id)
    })
    socket.binaryType = 'arraybuffer'
    return new Promise(resolve => {
      function rejectConnection(reason) {
        clearTimeout(timer)
        sockets.close(id)
        resolve(reason)
      }
      const timer = setTimeout(() => rejectConnection(-1), timeout)
      task.cancel = () => rejectConnection(-3)
      socket.onclose = () => rejectConnection(-11)
      socket.onopen = () => {
        clearTimeout(timer)
        socket.onopen = null
        socket.onclose = event => {
          state.end = [unsigned(0), unsigned(event.code), ...field(event.reason ?? ''), unsigned(+event.wasClean)]
          queue.finish(event.wasClean ? [unsigned(0)] : -11)
        }
        socket.onmessage = event => {
          const text = typeof event.data === 'string'
          if (text && event.data.length > limit) return queue.stop(-2)
          const bytes = text ? utf8.encode(event.data) : new Uint8Array(event.data)
          if (bytes.length > limit) queue.stop(-2)
          else queue.push([unsigned(1), unsigned(text ? 0 : 1), ...field(bytes)])
        }
        task.cancel = undefined
        resolve(supply(task, [unsigned(id)]))
      }
    })
  }
  host.web_async_ws_connect = runtime.suspend((address, length) => connect(address, length, false), -3)
  host.web_async_ws_connect_external = runtime.suspend((address, length) => connect(address, length, true), -3)
