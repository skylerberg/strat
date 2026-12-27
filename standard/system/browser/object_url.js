  function blobUrl(entry) {
    if (!globalThis.URL?.createObjectURL) throw unsupported
    return entry.url ??= URL.createObjectURL(entry.blob)
  }
  host.web_blob_url = id => {
    const entry = blobs.get(id >>> 0)
    if (!entry) return closed
    try { return supply(active, field(blobUrl(entry))) }
    catch (error) { return webError(error) }
  }
  host.web_blob_revoke = id => {
    const entry = blobs.get(id >>> 0)
    if (entry?.url) {
      URL.revokeObjectURL(entry.url)
      entry.url = undefined
    }
    return 0
  }
  host.web_blob_download = (id, address, length) => {
    if (!globalThis.document) return unsupported
    const entry = blobs.get(id >>> 0)
    if (!entry) return closed
    try {
      const name = decodeText.decode(view(address, length))
      if (!name) return invalid
      const link = document.createElement('a')
      link.download = name
      link.href = blobUrl(entry)
      link.rel = 'noopener noreferrer'
      link.click()
      return 0
    } catch (error) { return webError(error) }
  }
