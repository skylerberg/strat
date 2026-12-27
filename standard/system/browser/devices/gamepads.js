  host.web_device_gamepads = () => {
    if (!globalThis.navigator?.getGamepads) return unsupported
    try {
      const pads = Array.from(navigator.getGamepads()).filter(pad => pad?.connected)
      const parts = [unsigned(pads.length)]
      for (const pad of pads) {
        parts.push(unsigned(pad.index), ...field(pad.id), ...field(pad.mapping), unsigned(pad.axes.length),
          doubles(...pad.axes), unsigned(pad.buttons.length))
        for (const button of pad.buttons) parts.push(doubles(button.value), unsigned(+button.pressed), unsigned(+button.touched))
      }
      return supply(active, parts)
    } catch (error) { return webError(error) }
  }
