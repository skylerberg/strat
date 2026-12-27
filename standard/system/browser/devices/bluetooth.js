  host.web_async_device_request_bluetooth = pending(async (reader, request) => {
    if (!globalThis.navigator?.bluetooth) return unsupported
    const service = reader.text(), characteristic = reader.text()
    const device = await navigator.bluetooth.requestDevice({ filters: [{ services: [service] }] })
    if (request.stopped) return closed
    const server = await device.gatt.connect()
    try {
      if (request.stopped) throw closed
      const group = await server.getPrimaryService(service)
      if (request.stopped) throw closed
      const value = await group.getCharacteristic(characteristic)
      if (request.stopped) throw closed
      return [unsigned(peripheral('bluetooth', value, () => server.disconnect(), request))]
    } catch (error) { server.disconnect(); throw error }
  })
  host.web_async_device_bluetooth_read = deviceOperation('bluetooth', async value => deviceBytes(await value.readValue()))
  host.web_async_device_bluetooth_write = deviceOperation('bluetooth', async (value, reader) => {
    if (!value.writeValueWithResponse) return unsupported
    const bytes = reader.payload
    if (bytes.length > 512) return tooLarge
    await value.writeValueWithResponse(bytes)
    return 0
  })
