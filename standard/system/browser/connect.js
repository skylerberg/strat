  async function connect(address, length, external) {
    if (!globalThis.WebSocket || !globalThis.location) return unsupported
    if (sockets.size >= 64 || nextSocket > 0xffffffff) return overflow
    const reader = input(address, length)
    const url = reader.text(), count = reader.number()
    if (count > 128) return -2
    const protocols = Array.from({ length: count }, reader.text)
    const limit = reader.number(), timeout = reader.number()
    if (!limit || limit > 16777216 || timeout > 0x7fffffff) return invalid
    let socket
    try {
      const target = new URL(url, location.href)
      if (target.protocol === 'http:') target.protocol = 'ws:'
      if (target.protocol === 'https:') target.protocol = 'wss:'
      const local = target.host === location.host && target.protocol === (location.protocol === 'https:' ? 'wss:' : 'ws:')
      if (!local && !(external && target.protocol === 'wss:')) return invalid
      socket = new WebSocket(target, protocols)
    } catch { return invalid }
    const task = active, id = nextSocket++
    const capacity = Math.max(1048576, limit + 8)
    const queue = inbox(capacity)
    const state = { socket, queue, limit, capacity }
    sockets.set(id, state)
    socket.binaryType = 'arraybuffer'
    return new Promise(resolve => {
      function rejectConnection(reason) {
        clearTimeout(timer)
        releaseSocket(id, reason)
        resolve(reason)
      }
      const timer = setTimeout(() => rejectConnection(-1), timeout)
      task.cancel = () => rejectConnection(-3)
      socket.onclose = () => rejectConnection(-11)
      socket.onopen = () => {
        clearTimeout(timer)
        socket.onopen = null
        socket.onclose = event => {
          state.end = event.wasClean ? [unsigned(0)] : -11
          queue.finish(state.end)
        }
        socket.onmessage = event => {
          const text = typeof event.data === 'string'
          const bytes = text ? utf8.encode(event.data) : new Uint8Array(event.data)
          if (bytes.length > limit || !queue.push([unsigned(1), unsigned(text ? 0 : 1), ...field(bytes)])) {
            state.end = bytes.length > limit ? -2 : overflow
            queue.stop(state.end)
            socket.onclose = socket.onmessage = null
            socket.close()
          }
        }
        resolve(supply(task, [unsigned(id)]))
      }
    })
  }
  host.web_async_ws_connect = runtime.suspend((address, length) => connect(address, length, false), -3)
  host.web_async_ws_connect_external = runtime.suspend((address, length) => connect(address, length, true), -3)
