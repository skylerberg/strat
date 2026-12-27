  host.web_async_motion_load_font = pending(async (reader, request) => {
    if (!globalThis.document?.fonts || !globalThis.FontFace) return unsupported
    const family = reader.text(), bytes = reader.payload
    if (bytes.length > 16777216) return tooLarge
    const face = new FontFace(family, bytes.slice(), { weight: reader.text(), style: reader.text() })
    await face.load()
    if (request.stopped) return closed
    const id = fonts.add(face)
    if (id < 0) return id
    document.fonts.add(face)
    return [unsigned(id)]
  })
