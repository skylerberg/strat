  host.web_async_dom_encode_canvas = pending(async (reader, request) => {
    const node = pendingElement(request, reader.number())
    if (!(node instanceof HTMLCanvasElement)) return invalid
    const mime = ['image/png', 'image/jpeg', 'image/webp'][reader.number()]
    const quality = reader.double(), limit = reader.number()
    if (quality < 0 || quality > 1) return invalid
    const image = await new Promise(resolve => node.toBlob(resolve, mime, quality))
    if (!image || image.type !== mime) return unsupported
    return request.stopped ? closed : blobBytes(image, limit)
  })
