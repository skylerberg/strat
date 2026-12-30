  const gamepadEffects = ['dual-rumble', 'trigger-rumble']
  function gamepadActuator(index) {
    if (!globalThis.navigator?.getGamepads) throw unsupported
    const pad = navigator.getGamepads()[index]
    if (!pad?.connected) throw unavailable
    if (!pad.vibrationActuator) throw unsupported
    return pad.vibrationActuator
  }
  host.web_device_gamepad_effects = operation(reader => {
    const actuator = gamepadActuator(reader.number())
    if (!actuator.effects) return unsupported
    const effects = gamepadEffects.flatMap((effect, index) => actuator.effects.includes(effect) ? [unsigned(index)] : [])
    return [unsigned(effects.length), ...effects]
  })
