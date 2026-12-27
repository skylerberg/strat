  host.web_async_dom_start_capture = pending(async (reader, request) => {
    if (!globalThis.navigator?.mediaDevices?.getUserMedia) return unsupported
    const element = pendingElement(request, reader.number()), source = reader.number()
    return attachCapture(element, request, () => navigator.mediaDevices.getUserMedia({ audio: source !== 1, video: source !== 0 }))
  })
