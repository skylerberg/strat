  const activeEffects = new WeakMap()
  function hapticsResult(result) {
    if (result === 'complete') return [unsigned(0)]
    if (result === 'preempted') return [unsigned(1)]
    return -16
  }
  host.web_async_device_play_gamepad_effect = pending(async (reader, request) => {
    const actuator = gamepadActuator(reader.number())
    const effect = gamepadEffects[reader.number()]
    if (!actuator.playEffect || (actuator.effects && !actuator.effects.includes(effect))) return unsupported
    const duration = reader.number(), startDelay = reader.number()
    const strongMagnitude = reader.double(), weakMagnitude = reader.double()
    const leftTrigger = reader.double(), rightTrigger = reader.double()
    if ([strongMagnitude, weakMagnitude, leftTrigger, rightTrigger].some(value => value < 0 || value > 1)) return invalid
    const playback = actuator.playEffect(effect, {
      duration, startDelay, strongMagnitude, weakMagnitude, leftTrigger, rightTrigger
    })
    activeEffects.set(actuator, request)
    request.cancelWith(() => {
      if (activeEffects.get(actuator) === request) actuator.reset?.().catch(() => {})
    })
    try { return hapticsResult(await playback) }
    finally {
      if (activeEffects.get(actuator) === request) activeEffects.delete(actuator)
    }
  })
  host.web_async_device_reset_gamepad = pending(async reader => {
    const actuator = gamepadActuator(reader.number())
    if (!actuator.reset) return unsupported
    activeEffects.delete(actuator)
    return hapticsResult(await actuator.reset())
  })
