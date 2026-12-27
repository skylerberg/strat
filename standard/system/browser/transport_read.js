  async function readTransport(state, stream, request, convert) {
    if (stream.locked) return busy
    const reader = stream.getReader()
    const detach = () => reader.releaseLock()
    request.cancelWith(detach)
    state.streams.add(request.close)
    try {
      const { value, done } = await reader.read()
      if (request.stopped || state.ended) return closed
      return done ? [unsigned(0)] : convert(value)
    } finally {
      state.streams.delete(request.close)
      detach()
    }
  }
