  const blobs = resources(128, entry => {
    entry.detach?.()
    for (const close of entry.readers) close()
    if (entry.url) URL.revokeObjectURL(entry.url)
  })
  function registerBlob(blob, owner, created) {
    const entry = { blob, owner, readers: new Set() }
    const id = blobs.add(entry)
    if (id < 0) return id
    created?.push(id)
    if (owner) entry.detach = onRemoval(owner, () => blobs.close(id))
    return [unsigned(id), unsigned(blob.size)]
  }
  function storeBlob(blob, owner) {
    return supply(active, registerBlob(blob, owner))
  }
  host.web_blob_create = (address, size, mime, length) => {
    if (!globalThis.Blob) return unsupported
    try {
      const type = decodeText.decode(view(mime, length))
      return storeBlob(new Blob([view(address, size)], { type }))
    } catch (error) { return webError(error) }
  }
  host.web_blob_slice = (id, start, end) => {
    const entry = blobs.get(id >>> 0)
    if (!entry) return closed
    start = BigInt.asUintN(64, start)
    end = BigInt.asUintN(64, end)
    if (start > end || end > entry.blob.size) return invalid
    return storeBlob(entry.blob.slice(Number(start), Number(end), entry.blob.type), entry.owner)
  }
  host.web_blob_close = id => {
    blobs.close(id >>> 0)
    return 0
  }
