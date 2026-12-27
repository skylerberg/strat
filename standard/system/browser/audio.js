  function releaseAudioNode(node) {
    node.disconnect()
    node.port?.close()
    if (node.stop) {
      try { node.stop() } catch {}
    }
  }
  const contexts = resources(8, state => {
    for (const close of state.pending) close()
    for (const node of state.nodes.values()) releaseAudioNode(node)
    state.context.close().catch(() => {})
  })
  function audioState(reader) {
    const state = contexts.get(reader.number())
    if (!state) throw closed
    return state
  }
  function audioNode(state, id) {
    if (!id) return state.context.destination
    const node = state.nodes.get(id)
    if (!node) throw invalid
    return node
  }
  host.web_audio_open_audio = () => {
    if (!globalThis.AudioContext) return unsupported
    try {
      const context = new AudioContext()
      const id = contexts.add({ context, nodes: new Map(), clips: new Map(), pending: new Set() })
      if (id < 0) {
        context.close().catch(() => {})
        return id
      }
      return supply(active, [unsigned(id)])
    } catch (error) { return webError(error) }
  }
  host.web_audio_close_audio = operation(reader => { contexts.close(reader.number()); return 0 })
  host.web_audio_audio_time = operation(reader => [doubles(audioState(reader).context.currentTime)])
  host.web_audio_audio_command = operation(reader => {
    const state = audioState(reader)
    const { context, nodes, clips } = state
    const { number, double, text } = reader
    const command = number(), id = number()
    if (command === 14) return clips.get(id) && clips.delete(id) ? 0 : invalid
    if (!id) return invalid
    if (command <= 5) {
      if (nodes.has(id)) return invalid
      if (nodes.size >= 1024) return overflow
      let node
      switch (command) {
        case 0:
          node = context.createOscillator()
          node.type = ['sine', 'square', 'sawtooth', 'triangle'][number()]
          break
        case 1: node = context.createGain(); break
        case 2: node = context.createStereoPanner(); break
        case 3:
          node = context.createBiquadFilter()
          node.type = ['lowpass', 'highpass', 'bandpass', 'notch', 'allpass'][number()]
          break
        case 4: {
          const clip = clips.get(number())
          if (!clip) return invalid
          node = context.createBufferSource()
          node.buffer = clip
          node.loop = reader.flag()
          break
        }
        case 5:
          if (!globalThis.AudioWorkletNode) return unsupported
          node = new AudioWorkletNode(context, text())
          break
      }
      nodes.set(id, node)
      return 0
    }
    const node = audioNode(state, id)
    switch (command) {
      case 6: node.connect(audioNode(state, number())); break
      case 7: node.disconnect(); break
      case 8:
      case 9:
      case 10: {
        const param = node[['frequency', 'gain', 'pan', 'detune', 'playbackRate', 'Q'][number()]]
        if (!param) return invalid
        if (command === 8) param.setValueAtTime(double(), double())
        if (command === 9) param.linearRampToValueAtTime(double(), double())
        if (command === 10) param.cancelScheduledValues(double())
        break
      }
      case 11: node.start(double()); break
      case 12: node.stop(double()); break
      case 13:
        releaseAudioNode(node)
        nodes.delete(id)
        break
      default: return invalid
    }
    return 0
  })
