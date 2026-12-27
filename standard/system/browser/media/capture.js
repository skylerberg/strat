  const captures = new WeakMap()
  host.web_dom_stop_capture = operation(reader => {
    const element = mountedElement(reader.number())
    const release = captures.get(element)
    if (!release) return closed
    release()
    return 0
  })
  async function attachCapture(element, request, acquire) {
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
      stream = await acquire()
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
  }
