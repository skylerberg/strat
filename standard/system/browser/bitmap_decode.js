  host.web_async_gpu_decode_bitmap = pending(async (reader, request) => {
    if (!globalThis.createImageBitmap) return unsupported
    const source = blobs.get(reader.number())
    if (!source) return closed
    const image = await createImageBitmap(source.blob)
    if (request.stopped) { image.close(); return closed }
    return storeBitmap(image)
  })
