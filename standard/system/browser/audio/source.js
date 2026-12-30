  host.web_audio_audio_source = operation(reader => {
    const state = audioState(reader)
    const { context } = state
    const id = reader.number(), kind = reader.number()
    requireAudioSlot(state, id)
    const element = mediaElement(reader)
    let node
    if (kind === $$browserAudioSource.Element$$) {
      if (!context.createMediaElementSource) return unsupported
      node = context.createMediaElementSource(element)
    } else {
      const stream = element.srcObject
      if (!stream?.getAudioTracks) return unavailable
      if (kind === $$browserAudioSource.Stream$$) {
        if (!context.createMediaStreamSource) return unsupported
        node = context.createMediaStreamSource(stream)
      } else if (kind === $$browserAudioSource.Track$$) {
        if (!context.createMediaStreamTrackSource) return unsupported
        const track = stream.getAudioTracks()[reader.number()]
        if (!track) return unavailable
        node = context.createMediaStreamTrackSource(track)
      } else return invalid
    }
    state.nodes.set(id, node)
    audioRemovals.set(node, onRemoval(element, () => removeAudioNode(state, id)))
    return 0
  })
