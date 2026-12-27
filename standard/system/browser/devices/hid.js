  host.web_async_device_request_hid = pending(async (reader, request) => {
    if (!globalThis.navigator?.hid) return unsupported
    const [device] = await navigator.hid.requestDevice(deviceFilter(reader))
    if (!device || request.stopped) return -3
    await device.open()
    if (request.stopped) { await device.close(); return closed }
    const receive = event => {
      if (event.data.byteLength > 1048576) return queue.stop(tooLarge)
      queue.push([unsigned(event.reportId), ...deviceBytes(event.data)])
    }
    const queue = inbox(1048576, { detach: () => device.removeEventListener('inputreport', receive) })
    const id = peripheral('hid', device, () => device.close(), request, queue)
    device.addEventListener('inputreport', receive)
    return [unsigned(id)]
  })
  host.web_async_device_send_report = deviceOperation('hid', async (device, reader) => {
    const report = reader.number(), bytes = reader.payload
    if (report > 255 || bytes.length > 1048576) return invalid
    await device.sendReport(report, bytes)
    return 0
  })
  host.web_async_device_next_report = runtime.suspend(async (address, length) => {
    const entry = peripherals.get(input(address, length).number())
    return entry?.queue ? entry.queue.wait(active) : closed
  }, -3)
