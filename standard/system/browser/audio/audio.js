  const audioRemovals = new WeakMap()
  function releaseAudioNode(node) {
    audioRemovals.get(node)?.()
    audioRemovals.delete(node)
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
  function requireAudioSlot(state, id) {
    if (!id || state.nodes.has(id)) throw invalid
    if (state.nodes.size >= 1024) throw overflow
  }
  function removeAudioNode(state, id) {
    const node = audioNode(state, id)
    state.notices?.remove(node)
    releaseAudioNode(node)
    state.nodes.delete(id)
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
    const command = number()
    if (command === $$browserAudioCommand.ListenerPosition$$) {
      if (!context.listener?.setPosition) return unsupported
      context.listener.setPosition(double(), double(), double())
      return 0
    }
    if (command === $$browserAudioCommand.ListenerOrientation$$) {
      if (!context.listener?.setOrientation) return unsupported
      context.listener.setOrientation(double(), double(), double(), double(), double(), double())
      return 0
    }
    const id = number()
    if (command === $$browserAudioCommand.Forget$$) return clips.get(id) && clips.delete(id) ? 0 : invalid
    if (command === $$browserAudioCommand.Buffer$$) {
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
    switch (command) {
      case $$browserAudioCommand.ChannelCount$$: audioNode(state, id).channelCount = number(); return 0
      case $$browserAudioCommand.ChannelMode$$:
        audioNode(state, id).channelCountMode = ['max', 'clamped-max', 'explicit'][number()]
        return 0
      case $$browserAudioCommand.ChannelInterpretation$$:
        audioNode(state, id).channelInterpretation = ['speakers', 'discrete'][number()]
        return 0
    }
    if (!id) return invalid
    function createNode() {
      requireAudioSlot(state, id)
      let node
      switch (command) {
        case $$browserAudioCommand.Oscillator$$:
          node = context.createOscillator()
          node.type = ['sine', 'square', 'sawtooth', 'triangle'][number()]
          break
        case $$browserAudioCommand.Gain$$: node = context.createGain(); break
        case $$browserAudioCommand.Panner$$: node = context.createStereoPanner(); break
        case $$browserAudioCommand.Filter$$:
          node = context.createBiquadFilter()
          node.type = ['lowpass', 'highpass', 'bandpass', 'notch', 'allpass'][number()]
          break
        case $$browserAudioCommand.Sample$$: {
          const clip = clips.get(number())
          if (!clip) return invalid
          node = context.createBufferSource()
          node.buffer = clip
          node.loop = reader.flag()
          break
        }
        case $$browserAudioCommand.Worklet$$:
          if (!globalThis.AudioWorkletNode) return unsupported
          node = new AudioWorkletNode(context, text())
          break
        case $$browserAudioCommand.Constant$$: node = context.createConstantSource(); break
        case $$browserAudioCommand.Delay$$: node = context.createDelay(double()); break
        case $$browserAudioCommand.Analyser$$: node = context.createAnalyser(); node.fftSize = number(); break
        case $$browserAudioCommand.Compressor$$: node = context.createDynamicsCompressor(); break
        case $$browserAudioCommand.Splitter$$: node = context.createChannelSplitter(number()); break
        case $$browserAudioCommand.Merger$$: node = context.createChannelMerger(number()); break
        case $$browserAudioCommand.Spatial$$: node = context.createPanner(); break
        case $$browserAudioCommand.Convolver$$: {
          const buffer = clips.get(number())
          if (!buffer) return invalid
          node = context.createConvolver()
          node.buffer = buffer
          break
        }
        case $$browserAudioCommand.Shaper$$: node = context.createWaveShaper(); node.curve = audioValues(reader); break
        case $$browserAudioCommand.IIR$$: node = context.createIIRFilter(audioValues(reader, true), audioValues(reader, true)); break
        default: return invalid
      }
      if ('onended' in node) node.onended = () => state.notices?.push([unsigned(1), unsigned(id)], node)
      nodes.set(id, node)
      return 0
    }
    switch (command) {
      case $$browserAudioCommand.Connect$$: audioNode(state, id).connect(audioNode(state, number())); break
      case $$browserAudioCommand.Disconnect$$: audioNode(state, id).disconnect(); break
      case $$browserAudioCommand.DisconnectOutput$$: audioNode(state, id).disconnect(number()); break
      case $$browserAudioCommand.DisconnectRoute$$: {
        const source = audioNode(state, id), destination = audioNode(state, number()), output = number()
        if (reader.flag()) source.disconnect(destination, output, number())
        else source.disconnect(destination, output)
        break
      }
      case $$browserAudioCommand.ConnectParameter$$:
      case $$browserAudioCommand.DisconnectParameter$$: {
        const source = audioNode(state, id), parameter = audioParameter(audioNode(state, number()), number())
        if (command === $$browserAudioCommand.ConnectParameter$$) source.connect(parameter, number())
        else if (reader.flag()) source.disconnect(parameter, number())
        else source.disconnect(parameter)
        break
      }
      case $$browserAudioCommand.Set$$:
      case $$browserAudioCommand.Ramp$$:
      case $$browserAudioCommand.Cancel$$: {
        const param = audioParameter(audioNode(state, id), number())
        if (command === $$browserAudioCommand.Set$$) param.setValueAtTime(double(), double())
        if (command === $$browserAudioCommand.Ramp$$) param.linearRampToValueAtTime(double(), double())
        if (command === $$browserAudioCommand.Cancel$$) param.cancelScheduledValues(double())
        break
      }
      case $$browserAudioCommand.Start$$: audioNode(state, id).start(double()); break
      case $$browserAudioCommand.Stop$$: audioNode(state, id).stop(double()); break
      case $$browserAudioCommand.Release$$: removeAudioNode(state, id); break
      case $$browserAudioCommand.Route$$: audioNode(state, id).connect(audioNode(state, number()), number(), number()); break
      case $$browserAudioCommand.Unroute$$: audioNode(state, id).disconnect(audioNode(state, number())); break
      case $$browserAudioCommand.Periodic$$: audioNode(state, id).setPeriodicWave(context.createPeriodicWave(audioValues(reader), audioValues(reader))); break
      default: return createNode()
    }
    return 0
  })
