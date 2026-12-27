  function cacheName(reader) {
    if (!storagePrefix) throw unavailable
    if (!globalThis.caches) throw unsupported
    return storagePrefix + reader.text()
  }
  function cacheRequest(reader) {
    const url = new URL(reader.text(), location.href)
    if (url.origin !== location.origin || !['https:', 'http:'].includes(url.protocol)) throw denied
    return new Request(url)
  }
  host.web_async_offline_cache_put = pending(async (reader, request) => {
    const name = cacheName(reader), key = cacheRequest(reader), type = reader.text(), data = reader.payload
    if (data.length > 16777216) return tooLarge
    const response = new Response(data, { headers: { 'Content-Type': type } })
    const cache = await caches.open(name)
    if (request.stopped) return closed
    await cache.put(key, response)
    return 0
  })
  host.web_async_offline_cache_match = pending(async (reader, request) => {
    const name = cacheName(reader), key = cacheRequest(reader), limit = reader.number()
    const response = await caches.match(key, { cacheName: name })
    if (!response) return [unsigned(0)]
    if (request.stopped) return closed
    const body = readable(BigInt(Math.min(limit, 16777216)))
    request.cancelWith(() => body.stop(-3))
    try {
      body.attach(response.body)
      const { parts, size } = await collectBody(body)
      body.stop(0)
      return [unsigned(1), unsigned(size), ...parts]
    } finally { body.stop(closed) }
  })
  host.web_async_offline_cache_remove = pending(async (reader, request) => {
    const name = cacheName(reader), key = cacheRequest(reader)
    if (!await caches.has(name)) return [unsigned(0)]
    const cache = await caches.open(name)
    if (request.stopped) return closed
    return [unsigned(+await cache.delete(key))]
  })
  host.web_async_offline_delete_cache = pending(async reader => [unsigned(+await caches.delete(cacheName(reader)))])
