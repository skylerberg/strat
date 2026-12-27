  host.web_async_peripheral_usb_devices = suspendOperation(async request => {
    if (!globalThis.navigator?.usb) return unsupported
    const devices = await navigator.usb.getDevices()
    if (request.stopped) return closed
    if (devices.length > 32) return overflow
    const created = []
    try {
      const result = [unsigned(devices.length)]
      for (const device of devices) {
        const known = usbHandles.has(device)
        const id = usbHandle(device)
        if (!known) created.push(id)
        result.push(unsigned(id))
      }
      return result
    } catch (error) {
      for (const id of created) peripherals.close(id)
      throw error
    }
  })
  host.web_async_peripheral_choose_usb = pending(async (reader, request) => {
    if (!globalThis.navigator?.usb) return unsupported
    function filters() {
      const count = reader.number()
      if (count > 64) throw tooLarge
      return Array.from({ length: count }, () => {
        const filter = {}
        for (const key of ['vendorId', 'productId', 'classCode', 'subclassCode', 'protocolCode']) {
          if (!reader.flag()) continue
          const value = reader.number()
          if (value > (key.endsWith('Id') ? 65535 : 255)) throw invalid
          filter[key] = value
        }
        if (reader.flag()) filter.serialNumber = reader.text()
        return filter
      })
    }
    const device = await navigator.usb.requestDevice({ filters: filters(), exclusionFilters: filters() })
    return request.stopped ? closed : [unsigned(usbHandle(device))]
  })
