  host.web_async_rtc_encode_frame = pending(async (reader, request) => {
    if (!globalThis.VideoEncoder) return unsupported
    const image = bitmaps.get(reader.number())
    if (!image) return closed
    const codec = reader.text()
    let result
    const encoder = new VideoEncoder({
      output(chunk) {
        if (chunk.byteLength > 16777216) { result = tooLarge; return }
        const bytes = new Uint8Array(chunk.byteLength)
        chunk.copyTo(bytes)
        result = field(bytes)
      },
      error() { result = unavailable }
    })
    function close() { if (encoder.state !== 'closed') encoder.close() }
    request.cancelWith(close)
    try {
      encoder.configure({ codec, width: image.width, height: image.height })
      const frame = new VideoFrame(image, { timestamp: 0 })
      try { encoder.encode(frame, { keyFrame: true }) } finally { frame.close() }
      await encoder.flush()
      return result ?? unavailable
    } finally { close() }
  })
  host.web_async_rtc_decode_frame = pending(async (reader, request) => {
    if (!globalThis.VideoDecoder || !globalThis.createImageBitmap) return unsupported
    const codec = reader.text(), data = reader.payload
    if (data.length > 16777216) return tooLarge
    let frame
    const decoder = new VideoDecoder({
      output(value) { frame?.close(); frame = value },
      error() {}
    })
    function close() { if (decoder.state !== 'closed') decoder.close() }
    request.cancelWith(close)
    try {
      decoder.configure({ codec })
      decoder.decode(new EncodedVideoChunk({ type: 'key', timestamp: 0, data }))
      await decoder.flush()
      if (!frame) return unavailable
      const image = await createImageBitmap(frame)
      if (request.stopped) { image.close(); return closed }
      return storeBitmap(image)
    } finally { frame?.close(); close() }
  })
