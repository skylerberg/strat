  function audioOperation(run) {
    return pending(async (reader, request) => {
      const state = audioState(reader)
      state.pending.add(request.close)
      try { return await run(state, reader, request) }
      finally { state.pending.delete(request.close) }
    })
  }
  host.web_async_audio_run_audio = audioOperation(async ({ context }, reader) => {
    if (reader.flag()) await context.resume()
    else await context.suspend()
    return 0
  })
  host.web_async_audio_load_worklet = audioOperation(async ({ context }, reader) => {
    if (!context.audioWorklet) return unsupported
    await context.audioWorklet.addModule(moduleURL(platform.audioWorklets, reader.text()))
    return 0
  })
  host.web_async_audio_decode_audio = audioOperation(async ({ context, clips }, reader, request) => {
    const id = reader.number(), encoded = reader.payload
    if (clips.has(id)) return busy
    if (clips.size >= 128) return overflow
    if (encoded.length > 16777216) return tooLarge
    clips.set(id, null)
    try {
      const clip = await context.decodeAudioData(encoded.slice().buffer)
      if (request.stopped) return closed
      clips.set(id, clip)
      return [doubles(clip.duration)]
    } finally {
      if (!clips.get(id)) clips.delete(id)
    }
  })
