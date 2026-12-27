  host.web_async_device_request_usb = pending(async (reader, request) => {
    if (!globalThis.navigator?.usb) return unsupported
    const filter = deviceFilter(reader), configuration = reader.number(), number = reader.number()
    if (!configuration || configuration > 255 || number > 255) return invalid
    const device = await navigator.usb.requestDevice(filter)
    if (request.stopped) return closed
    try {
      await device.open()
      if (request.stopped) throw closed
      await device.selectConfiguration(configuration)
      if (request.stopped) throw closed
      await device.claimInterface(number)
      if (request.stopped) throw closed
      return [unsigned(peripheral('usb', device, () => device.close(), request))]
    } catch (error) {
      if (device.opened) await device.close().catch(() => {})
      throw error
    }
  })
  host.web_async_device_usb_read = deviceOperation('usb', async (device, reader) => {
    const endpoint = reader.number(), limit = reader.number()
    if (endpoint < 1 || endpoint > 15 || !limit || limit > 1048576) return invalid
    const result = await device.transferIn(endpoint, limit)
    return result.status === 'ok' ? deviceBytes(result.data) : unavailable
  })
  host.web_async_device_usb_write = deviceOperation('usb', async (device, reader) => {
    const endpoint = reader.number(), data = reader.data()
    if (endpoint < 1 || endpoint > 15 || data.length > 1048576) return invalid
    const result = await device.transferOut(endpoint, data)
    return result.status === 'ok' ? [unsigned(result.bytesWritten)] : unavailable
  })
