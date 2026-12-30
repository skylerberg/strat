  host.web_sound_offline_audio = operation(reader => {
    if (!globalThis.OfflineAudioContext) return unsupported
    const channels = reader.number(), frames = reader.number(), rate = reader.double()
    if (!channels || channels > 32 || !frames) return invalid
    if (channels * frames > 16777216) return tooLarge
    return registerAudio(new OfflineAudioContext(channels, frames, rate))
  })
  host.web_sound_audio_samples = operation(reader => {
    const buffer = audioState(reader).clips.get(reader.number())
    if (!buffer) return invalid
    const channel = reader.number(), offset = reader.number(), count = reader.number()
    if (channel >= buffer.numberOfChannels || offset + count > buffer.length) return invalid
    if (count > 65536) return tooLarge
    const data = new Float32Array(count)
    buffer.copyFromChannel(data, channel, offset)
    return [unsigned(count), new Uint8Array(data.buffer)]
  })
  host.web_sound_audio_info = operation(reader => {
    const { context } = audioState(reader)
    const optional = value => value === undefined ? [unsigned(0)] : [unsigned(1), doubles(value)]
    return [doubles(context.sampleRate), ...field(context.state), ...optional(context.baseLatency),
      ...optional(context.outputLatency), ...(context.renderQuantumSize === undefined ? [unsigned(0)] : [unsigned(1), unsigned(context.renderQuantumSize)]),
      unsigned(context.destination.maxChannelCount)]
  })
  host.web_sound_audio_sink = operation(reader => {
    const { context } = audioState(reader)
    if (!('sinkId' in context)) return unsupported
    return typeof context.sinkId === 'string' ? [unsigned(1), ...field(context.sinkId)] : [unsigned(0)]
  })
  host.web_sound_output_time = operation(reader => {
    const { context } = audioState(reader)
    if (!context.getOutputTimestamp) return unsupported
    const stamp = context.getOutputTimestamp()
    return [doubles(stamp.contextTime, stamp.performanceTime)]
  })
  host.web_sound_node_info = operation(reader => {
    const id = reader.number(), state = contexts.get(id)
    if (!state) return closed
    const node = audioNode(state, reader.number())
    if (node.context !== state.context) return invalid
    return [unsigned(node.numberOfInputs), unsigned(node.numberOfOutputs), unsigned(node.channelCount),
      ...field(node.channelCountMode), ...field(node.channelInterpretation), unsigned(id)]
  })
  function listenerParameter(reader) {
    const listener = audioState(reader).context.listener
    const name = ['positionX', 'positionY', 'positionZ', 'forwardX', 'forwardY', 'forwardZ', 'upX', 'upY', 'upZ'][reader.number()]
    if (!listener?.[name]) throw unsupported
    return listener[name]
  }
  function nodeParameter(reader) {
    return audioParameter(audioNode(audioState(reader), reader.number()), reader.number())
  }
  function parameterFields(param) {
    return [doubles(param.value, param.defaultValue, param.minValue, param.maxValue), ...field(param.automationRate)]
  }
  host.web_sound_parameter_info = operation(reader => parameterFields(nodeParameter(reader)))
  host.web_sound_listener_info = operation(reader => parameterFields(listenerParameter(reader)))
  host.web_sound_automate = operation(reader => automateParameter(reader, nodeParameter(reader)))
  host.web_sound_automate_listener = operation(reader => automateParameter(reader, listenerParameter(reader)))
  function automateParameter(reader, param) {
    switch (reader.number()) {
      case $$browserAutomation.Exponential$$: param.exponentialRampToValueAtTime(reader.double(), reader.double()); break
      case $$browserAutomation.Target$$: param.setTargetAtTime(reader.double(), reader.double(), reader.double()); break
      case $$browserAutomation.Curve$$: param.setValueCurveAtTime(audioValues(reader), reader.double(), reader.double()); break
      case $$browserAutomation.Hold$$:
        if (!param.cancelAndHoldAtTime) return unsupported
        param.cancelAndHoldAtTime(reader.double())
        break
      case $$browserAutomation.Value$$: param.value = reader.double(); break
      case $$browserAutomation.BlockRate$$: param.automationRate = reader.flag() ? 'k-rate' : 'a-rate'; break
      default: return invalid
    }
    return 0
  }
  host.web_sound_poll_audio = (address, length) => {
    try { return notices(audioState(input(address, length))).poll(active) } catch (error) { return webError(error) }
  }
  host.web_sound_analyser_data = operation(reader => {
    const node = audioNode(audioState(reader), reader.number())
    if (!node.getByteFrequencyData) return invalid
    const frequency = reader.flag()
    const bytes = new Uint8Array(frequency ? node.frequencyBinCount : node.fftSize)
    if (frequency) node.getByteFrequencyData(bytes)
    else node.getByteTimeDomainData(bytes)
    return field(bytes)
  })
