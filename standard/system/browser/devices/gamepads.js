  function gamepadFields(pad) {
    const parts = [unsigned(pad.index), ...field(pad.id), ...field(pad.mapping), unsigned(pad.axes.length),
      doubles(...pad.axes), unsigned(pad.buttons.length)]
    for (const button of pad.buttons) parts.push(doubles(button.value), unsigned(+button.pressed), unsigned(+button.touched))
    return parts
  }
  host.web_device_gamepads = () => {
    if (!globalThis.navigator?.getGamepads) return unsupported
    try {
      const pads = Array.from(navigator.getGamepads()).filter(pad => pad?.connected)
      return supply(active, [unsigned(pads.length), ...pads.flatMap(gamepadFields)])
    } catch (error) { return webError(error) }
  }
