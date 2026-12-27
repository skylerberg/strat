  host.web_async_codecs_codec_supported = pending(async reader => {
    const { type, config } = codecConfiguration(reader)
    return [unsigned(+(await type.isConfigSupported(config)).supported)]
  })
  host.web_async_codecs_next_codec = runtime.suspend(async (address, length) => {
    try { return getCodec(input(address, length)).queue.wait(active) } catch (error) { return webError(error) }
  }, -3)
  host.web_async_codecs_flush_codec = pending(async reader => {
    await getCodec(reader).codec.flush()
    return 0
  })
  host.web_async_codecs_frame_bitmap = pending(async (reader, request) => {
    const image = await createImageBitmap(getFrame(reader))
    if (request.stopped) { image.close(); return closed }
    return storeBitmap(image)
  })
  host.web_async_codecs_frame_bytes = pending(async reader => {
    const frame = getFrame(reader), limit = reader.number()
    const options = frame.sampleRate ? { planeIndex: 0, format: 'f32' } : { format: 'RGBA' }
    const size = frame.allocationSize(options)
    if (size > limit || size > 16777216) return tooLarge
    const bytes = new Uint8Array(size)
    await frame.copyTo(bytes, options)
    return field(bytes)
  })
