  host.web_device_watch_gamepads = () => {
    if (!globalThis.navigator?.getGamepads || !globalThis.window) return unsupported
    return supply(active, subscribeTo(queue => {
      const controller = new AbortController()
      for (const name of ['gamepadconnected', 'gamepaddisconnected']) {
        window.addEventListener(name, event => {
          const pad = event.gamepad
          if (!pad) return
          try {
            queue.push([unsigned(10), unsigned(+(name === 'gamepadconnected')), ...gamepadFields(pad), doubles(pad.timestamp)])
          } catch (error) { queue.stop(webError(error)) }
        }, { signal: controller.signal })
      }
      return () => controller.abort()
    }))
  }
