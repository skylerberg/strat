  host.web_async_device_request_serial = pending(async (reader, request) => {
    if (!globalThis.navigator?.serial) return unsupported
    const baudRate = reader.number()
    if (!baudRate) return invalid
    const port = await navigator.serial.requestPort()
    if (request.stopped) return closed
    await port.open({ baudRate })
    if (request.stopped) { await port.close(); return closed }
    const entry = { reading: false, ioError: unavailable }
    const inputId = bodies.add(entry)
    if (inputId < 0) { await port.close(); return inputId }
    entry.body = readable(undefined, undefined, () => clearTail(entry))
    let writer, outputId
    async function release() {
      bodies.close(inputId, closed)
      if (outputId > 0) destinations.close(outputId, closed)
      if (writer) {
        await writer.closed.catch(() => {})
        writer.releaseLock()
      }
      await port.close()
    }
    try {
      entry.body.attach(port.readable)
      writer = port.writable.getWriter()
      outputId = destinations.add({ writer })
      if (outputId < 0) { abandon(writer); throw outputId }
    } catch (error) { await release(); throw error }
    const id = peripheral('serial', port, release, request)
    return [unsigned(id), unsigned(inputId), unsigned(outputId)]
  })
