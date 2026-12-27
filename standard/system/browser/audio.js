  function releaseAudioNode(node) {
    node.onended = null
    node.disconnect()
    node.port?.close()
    if (node.stop) {
      try { node.stop() } catch {}
    }
  }
  const contexts = resources(8, state => {
    state.context.onstatechange = state.context.onsinkchange = state.context.onerror = null
    state.notices?.stop(closed)
    for (const close of state.pending) close()
    for (const node of state.nodes.values()) releaseAudioNode(node)
    state.context.close?.().catch(() => {})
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
  function registerAudio(context) {
    const state = { context, nodes: new Map(), clips: new Map(), pending: new Set() }
    const id = contexts.add(state)
    if (id < 0) { context.close?.().catch(() => {}); return id }
    context.onstatechange = () => state.notices?.push([unsigned(0), ...field(context.state)])
    context.onsinkchange = () => state.notices?.push([unsigned(2)])
    context.onerror = () => state.notices?.push([unsigned(3)])
    return [unsigned(id)]
  }
  function notices(state) {
    return state.notices ??= inbox(65536, { notify: platform.onEvents })
  }
  function audioParameter(node, index) {
    const parameter = node[['frequency', 'gain', 'pan', 'detune', 'playbackRate', 'Q', 'offset', 'delayTime',
      'threshold', 'knee', 'ratio', 'attack', 'release', 'positionX', 'positionY', 'positionZ'][index]]
    if (!(parameter instanceof AudioParam)) throw invalid
    return parameter
  }
  function audioValues(reader, wide = false) {
    const count = reader.number()
    if (count > 4194304) throw tooLarge
    return wide ? Float64Array.from({ length: count }, reader.double) : Float32Array.from({ length: count }, reader.single)
  }
  host.web_audio_open_audio = () => {
    if (!globalThis.AudioContext) return unsupported
    try { return supply(active, registerAudio(new AudioContext())) }
    catch (error) { return webError(error) }
  }
  host.web_audio_close_audio = operation(reader => { contexts.close(reader.number()); return 0 })
  host.web_audio_audio_time = operation(reader => [doubles(audioState(reader).context.currentTime)])
  host.web_audio_audio_command = operation(reader => {
    const state = audioState(reader)
    const { context, nodes, clips } = state
    const { number, double, text } = reader
    const command = number(), id = number()
    if (command === 14) return clips.get(id) && clips.delete(id) ? 0 : invalid
    if (command === 25) {
      const count = number()
      if (!count || count > 32 || clips.has(id)) return invalid
      if (clips.size >= 128) return overflow
      const channels = []
      for (let i = 0; i < count; i++) {
        const data = audioValues(reader)
        if (!data.length || data.length * count > 4194304 || (i && data.length !== channels[0].length)) return invalid
        channels.push(data)
      }
      const buffer = context.createBuffer(count, channels[0].length, double())
      channels.forEach((channel, index) => buffer.copyToChannel(channel, index))
      clips.set(id, buffer)
      return 0
    }
    if (!id) return invalid
    if (command <= 5 || (command >= 15 && command <= 24)) {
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
        case 15: node = context.createConstantSource(); break
        case 16: node = context.createDelay(double()); break
        case 17: node = context.createAnalyser(); node.fftSize = number(); break
        case 18: node = context.createDynamicsCompressor(); break
        case 19: node = context.createChannelSplitter(number()); break
        case 20: node = context.createChannelMerger(number()); break
        case 21: node = context.createPanner(); break
        case 22: {
          const buffer = clips.get(number())
          if (!buffer) return invalid
          node = context.createConvolver()
          node.buffer = buffer
          break
        }
        case 23: node = context.createWaveShaper(); node.curve = audioValues(reader); break
        case 24: node = context.createIIRFilter(audioValues(reader, true), audioValues(reader, true)); break
      }
      if ('onended' in node) node.onended = () => state.notices?.push([unsigned(1), unsigned(id)], node)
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
        const param = audioParameter(node, number())
        if (command === 8) param.setValueAtTime(double(), double())
        if (command === 9) param.linearRampToValueAtTime(double(), double())
        if (command === 10) param.cancelScheduledValues(double())
        break
      }
      case 11: node.start(double()); break
      case 12: node.stop(double()); break
      case 13:
        state.notices?.remove(node)
        releaseAudioNode(node)
        nodes.delete(id)
        break
      case 26: node.connect(audioNode(state, number()), number(), number()); break
      case 27: node.disconnect(audioNode(state, number())); break
      case 28: node.setPeriodicWave(context.createPeriodicWave(audioValues(reader), audioValues(reader))); break
      default: return invalid
    }
    return 0
  })
