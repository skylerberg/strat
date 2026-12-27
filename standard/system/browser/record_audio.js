  host.web_audio_record_audio = operation(reader => {
    const state = audioState(reader)
    const source = audioNode(state, reader.number())
    const destination = state.context.createMediaStreamDestination()
    function release() {
      try { source.disconnect(destination) } catch {}
      for (const track of destination.stream.getTracks()) track.stop()
    }
    try {
      return recordStream(reader, destination.stream, close => {
        source.connect(destination)
        state.pending.add(close)
        return () => state.pending.delete(close)
      }, release)
    } catch (error) {
      release()
      throw error
    }
  })
