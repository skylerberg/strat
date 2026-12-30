  const codecs = resources(32, state => state.queue.stop(closed))
  function codecConfiguration(reader) {
    const kind = reader.number()
    const type = [globalThis.VideoEncoder, globalThis.VideoDecoder, globalThis.AudioEncoder, globalThis.AudioDecoder][kind]
    if (!type) throw unsupported
    const config = { codec: reader.text() }
    if (kind === 0) {
      config.width = reader.number()
      config.height = reader.number()
      config.bitrate = reader.number()
      config.framerate = reader.double()
    } else if (kind >= 2) {
      config.sampleRate = reader.number()
      config.numberOfChannels = reader.number()
      if (kind === 2) config.bitrate = reader.number()
    }
    if (kind % 2) {
      const description = reader.data()
      if (description.length) config.description = description.slice()
    }
    return { kind, type, config }
  }
  function getCodec(reader) {
    const state = codecs.get(reader.number())
    if (!state) throw closed
    return state
  }
  function durationFields(duration) {
    return duration == null ? [unsigned(0)] : [unsigned(1), doubles(duration)]
  }
  function codecQueue(state) {
    const waiting = new Set()
    const queue = inbox(16777216, {
      notify: platform.onEvents,
      onTake: id => waiting.delete(id),
      detach() {
        for (const id of waiting) mediaFrames.close(id)
        waiting.clear()
        if (!state.resetting && state.codec?.state !== 'closed') state.codec?.close()
      }
    })
    state.queue = queue
    state.waiting = waiting
  }
  function emitCodec(state, output, metadata) {
    try {
      if (state.kind % 2) {
        const id = frameId(output)
        state.waiting.add(id)
        state.queue.push([unsigned(1), unsigned(id)], id)
      } else {
        if (output.byteLength > 16777216) throw tooLarge
        const bytes = new Uint8Array(output.byteLength)
        output.copyTo(bytes)
        const description = metadata?.decoderConfig?.description
        state.queue.push([unsigned(0), unsigned(+(output.type === 'key')), doubles(output.timestamp),
          ...durationFields(output.duration), ...field(bytes), ...field(new Uint8Array(description))])
      }
    } catch (error) { state.queue.stop(webError(error)) }
  }
  host.web_codecs_open_codec = operation(reader => {
    const { kind, type, config } = codecConfiguration(reader)
    const state = { kind }
    codecQueue(state)
    const id = codecs.add(state)
    if (id < 0) return id
    try {
      state.codec = new type({
        output: (data, metadata) => emitCodec(state, data, metadata),
        error: () => state.queue.stop(unavailable)
      })
      if (reader.flag()) state.codec.ondequeue = () => state.queue.push([unsigned(2)], state, true)
      state.codec.configure(config)
      return [unsigned(id)]
    } catch (error) { codecs.close(id); throw error }
  })
  host.web_codecs_configure_codec = operation(reader => {
    const state = getCodec(reader), { kind, config } = codecConfiguration(reader)
    if (state.kind !== kind) return invalid
    state.codec.configure(config)
    return 0
  })
  function codecDepth(codec) { return codec.encodeQueueSize ?? codec.decodeQueueSize }
  host.web_codecs_codec_info = operation(reader => {
    const { codec } = getCodec(reader)
    return [...field(codec.state), unsigned(codecDepth(codec))]
  })
  host.web_codecs_submit_frame = operation(reader => {
    const { kind, codec } = getCodec(reader), frame = getFrame(reader), keyFrame = reader.flag()
    if (codecDepth(codec) >= 64) return busy
    if (kind === 0) codec.encode(frame, { keyFrame })
    else if (kind === 2) codec.encode(frame)
    else return invalid
    return 0
  })
  host.web_codecs_submit_packet = operation(reader => {
    const { kind, codec } = getCodec(reader)
    if (!(kind % 2)) return invalid
    if (codecDepth(codec) >= 64) return busy
    const type = reader.flag() ? 'key' : 'delta', timestamp = reader.double()
    const duration = reader.flag() ? reader.double() : undefined
    const data = reader.payload
    if (data.length > 16777216) return tooLarge
    const Chunk = kind === 1 ? EncodedVideoChunk : EncodedAudioChunk
    codec.decode(new Chunk({ type, timestamp, duration, data }))
    return 0
  })
  host.web_codecs_poll_codec = (address, length) => {
    try { return getCodec(input(address, length)).queue.poll(active) } catch (error) { return webError(error) }
  }
  host.web_codecs_reset_codec = operation(reader => {
    const state = getCodec(reader)
    state.codec.reset()
    state.resetting = true
    state.queue.stop(-3)
    state.resetting = false
    codecQueue(state)
    return 0
  })
  host.web_codecs_close_codec = operation(reader => { codecs.close(reader.number()); return 0 })
  host.web_codecs_video_frame = operation(reader => {
    if (!globalThis.VideoFrame) return unsupported
    const image = bitmaps.get(reader.number())
    if (!image) return closed
    const timestamp = reader.double(), duration = reader.flag() ? reader.double() : undefined
    return [unsigned(frameId(new VideoFrame(image, { timestamp, duration })))]
  })
  host.web_codecs_audio_frame = operation(reader => {
    if (!globalThis.AudioData) return unsupported
    const length = reader.number()
    if (length > 4194304) return tooLarge
    const data = reader.take(length * 4), numberOfChannels = reader.number()
    if (!numberOfChannels || length % numberOfChannels) return invalid
    const frame = new AudioData({ format: 'f32', data: data.slice(), numberOfChannels, numberOfFrames: length / numberOfChannels,
      sampleRate: reader.number(), timestamp: reader.double() })
    return [unsigned(frameId(frame))]
  })
  host.web_codecs_video_info = operation(reader => {
    const frame = getFrame(reader)
    if (!frame.codedRect) return invalid
    const rect = value => doubles(value.x, value.y, value.width, value.height)
    const color = frame.colorSpace
    const component = value => value == null ? [unsigned(0)] : [unsigned(1), ...field(value)]
    return [...(frame.format ? [unsigned(1), ...field(frame.format)] : [unsigned(0)]),
      unsigned(frame.codedWidth), unsigned(frame.codedHeight), rect(frame.codedRect), rect(frame.visibleRect),
      unsigned(frame.rotation ?? 0), unsigned(+!!frame.flip), unsigned(frame.displayWidth), unsigned(frame.displayHeight),
      ...durationFields(frame.duration), doubles(frame.timestamp),
      ...component(color?.primaries), ...component(color?.transfer), ...component(color?.matrix),
      ...(color?.fullRange == null ? [unsigned(0)] : [unsigned(1), unsigned(+color.fullRange)])]
  })
  host.web_codecs_video_metadata = operation(reader => {
    const frame = getFrame(reader)
    if (!frame.codedRect) return invalid
    if (!frame.metadata) return unsupported
    const { backgroundSegmentationMask, ...metadata } = frame.metadata()
    const properties = field(JSON.stringify(metadata))
    if (!backgroundSegmentationMask) return [...properties, unsigned(0)]
    const mask = storeBitmap(backgroundSegmentationMask)
    return typeof mask === 'number' ? mask : [...properties, unsigned(1), ...mask]
  })
  host.web_codecs_audio_frame_info = operation(reader => {
    const frame = getFrame(reader)
    if (!frame.sampleRate) return invalid
    return [doubles(frame.sampleRate), unsigned(frame.numberOfChannels), unsigned(frame.numberOfFrames),
      doubles(frame.timestamp, frame.duration)]
  })
  host.web_codecs_clone_frame = operation(reader => [unsigned(frameId(getFrame(reader).clone()))])
  host.web_codecs_close_frame = operation(reader => { mediaFrames.close(reader.number()); return 0 })
