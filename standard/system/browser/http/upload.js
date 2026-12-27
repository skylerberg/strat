  host.web_async_network_upload = pending(async (reader, request) => {
    const sourceId = reader.number(), source = bodies.get(sourceId)
    if (!source) return closed
    if (source.reading) return busy
    const method = ['POST', 'PUT', 'PATCH'][reader.number()]
    const url = new URL(reader.text(), location.href), type = reader.text(), timeout = reader.number()
    if (!['http:', 'https:'].includes(url.protocol)) return invalid
    if (!globalThis.ReadableStream || !('duplex' in Request.prototype)) return unsupported
    const stream = new ReadableStream({
      async pull(controller) {
        const bytes = source.tail ?? await source.body.next(source.idle)
        if (source.body.failure !== undefined) throw source.body.failure
        clearTail(source)
        if (bytes) controller.enqueue(bytes)
        else controller.close()
      },
      cancel() { bodies.close(sourceId, -3) }
    }, { highWaterMark: 0 })
    const target = new Request(url, { method, body: stream, duplex: 'half', headers: { 'Content-Type': type },
      credentials: 'omit', mode: 'cors', redirect: 'error', referrerPolicy: 'no-referrer' })
    const entry = { reading: false, ioError: -11 }
    entry.body = fetchBody(undefined, timeout, () => clearTail(entry))
    const id = bodies.add(entry)
    if (id < 0) { entry.body.stop(id); return id }
    source.reading = true
    request.cancelWith(() => {
      bodies.close(sourceId, -3)
      bodies.close(id, -3)
    })
    try {
      const response = await entry.body.open(target)
      return responseFields(response, id)
    } catch (error) {
      const code = fetchFailure(entry.body, error)
      bodies.close(id, code)
      return code
    } finally { bodies.close(sourceId, closed) }
  })
