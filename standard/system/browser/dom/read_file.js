  host.web_async_dom_read_file = pending(async (reader, request) => {
    const files = selection(pendingElement(request, reader.number()), reader)
    const file = files[reader.number()], limit = reader.number()
    if (!file) return invalid
    if (file.size > limit || file.size > 0x7ffffff0) return tooLarge
    const body = readable(BigInt(limit))
    request.cancelWith(() => body.stop(-3))
    try {
      body.attach(file.stream())
      const { parts, size } = await collectBody(body)
      body.stop(0)
      return [unsigned(size), ...parts]
    } catch (error) {
      const code = body.failure ?? webError(error)
      body.stop(code)
      return code
    }
  })
