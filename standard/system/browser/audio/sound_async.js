  host.web_async_sound_render_audio = audioOperation(async (state, reader, request) => {
    const id = reader.number()
    if (!state.context.startRendering || state.clips.has(id)) return invalid
    if (state.clips.size >= 128) return overflow
    state.clips.set(id, null)
    try {
      const clip = await state.context.startRendering()
      if (request.stopped) return closed
      state.clips.set(id, clip)
      return 0
    } finally {
      if (!state.clips.get(id)) state.clips.delete(id)
    }
  })
  host.web_async_sound_next_audio = runtime.suspend(async (address, length) => {
    try { return notices(audioState(input(address, length))).wait(active) } catch (error) { return webError(error) }
  }, -3)
  host.web_async_sound_set_audio_sink = audioOperation(async ({ context }, reader) => {
    if (!context.setSinkId) return unsupported
    await context.setSinkId(reader.text())
    return 0
  })
