  function usbDescriptor(device) {
    const fields = []
    function numbers(...values) { for (const value of values) fields.push(unsigned(value)) }
    function optional(value) {
      numbers(+(value != null))
      if (value != null) fields.push(...field(value))
    }
    numbers(device.usbVersionMajor, device.usbVersionMinor, device.usbVersionSubminor,
      device.deviceClass, device.deviceSubclass, device.deviceProtocol, device.vendorId, device.productId,
      device.deviceVersionMajor, device.deviceVersionMinor, device.deviceVersionSubminor)
    optional(device.manufacturerName)
    optional(device.productName)
    optional(device.serialNumber)
    numbers(+device.opened, +!!device.configuration)
    if (device.configuration) numbers(device.configuration.configurationValue)
    numbers(device.configurations.length)
    for (const config of device.configurations) {
      numbers(config.configurationValue)
      optional(config.configurationName)
      numbers(config.interfaces.length)
      for (const iface of config.interfaces) {
        numbers(iface.interfaceNumber, +iface.claimed, iface.alternate.alternateSetting, iface.alternates.length)
        for (const alt of iface.alternates) {
          numbers(alt.alternateSetting, alt.interfaceClass, alt.interfaceSubclass, alt.interfaceProtocol)
          optional(alt.interfaceName)
          numbers(alt.endpoints.length)
          for (const endpoint of alt.endpoints) {
            numbers(endpoint.endpointNumber, +(endpoint.direction === 'out'),
              ['bulk', 'interrupt', 'isochronous'].indexOf(endpoint.type), endpoint.packetSize)
          }
        }
      }
    }
    return fields
  }
  host.web_peripheral_usb_descriptor = operation(reader => {
    const entry = peripherals.get(reader.number())
    if (!entry) return closed
    return entry.kind === 'usb' ? usbDescriptor(entry.device) : invalid
  })
  host.web_peripheral_watch_usb = () => {
    if (!globalThis.navigator?.usb) return unsupported
    return supply(active, subscribeTo(queue => {
      const controller = new AbortController()
      for (const name of ['connect', 'disconnect']) {
        navigator.usb.addEventListener(name, event => {
          try {
            const parts = usbDescriptor(event.device)
            if (parts.length > 16384) return queue.stop(overflow)
            queue.push([unsigned(7), unsigned(+(name === 'connect')), ...parts])
          } catch { queue.stop(unavailable) }
        }, { signal: controller.signal })
      }
      return () => controller.abort()
    }))
  }
