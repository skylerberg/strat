  host.web_blob_open = id => {
    const source = blobs.get(id >>> 0)
    if (!source) return closed
    if (!source.blob.stream) return unsupported
    const entry = { reading: false, ioError: unavailable }
    const bodyId = bodies.add(entry)
    if (bodyId < 0) return bodyId
    const close = () => bodies.close(bodyId, closed)
    entry.body = readable(undefined, undefined, () => {
      source.readers.delete(close)
      clearTail(entry)
    })
    try {
      entry.body.attach(source.blob.stream())
      source.readers.add(close)
      return supply(active, [unsigned(bodyId)])
    } catch (error) {
      close()
      return webError(error)
    }
  }
