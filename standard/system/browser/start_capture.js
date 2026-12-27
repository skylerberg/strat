  host.web_async_dom_start_capture = pending(async (reader, request) => {
    if (!globalThis.navigator?.mediaDevices?.getUserMedia) return unsupported
    const element = request.element(reader.number()), source = reader.number()
    if (!(element instanceof HTMLMediaElement)) return invalid
    if (captures.has(element) || element.srcObject) return busy
    let stream, detach
    function release() {
      detach?.()
      if (captures.get(element) === request.close || captures.get(element) === release) captures.delete(element)
      if (stream) {
        for (const track of stream.getTracks()) track.stop()
        if (element.srcObject === stream) element.srcObject = null
      }
    }
    captures.set(element, request.close)
    request.cancelWith(release)
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: source !== 1, video: source !== 0 })
      if (request.stopped || captures.get(element) !== request.close) {
        release()
        return closed
      }
      captures.set(element, release)
      element.srcObject = stream
      detach = onRemoval(element, release)
      return 0
    } catch (error) {
      release()
      throw error
    }
  })
