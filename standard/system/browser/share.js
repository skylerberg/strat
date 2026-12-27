  host.web_async_device_share = pending(async reader => {
    if (!globalThis.navigator?.share) return unsupported
    const title = reader.text(), text = reader.text(), url = reader.text()
    const data = { title, text }
    if (url) {
      const target = new URL(url, location.href)
      if (!['http:', 'https:'].includes(target.protocol)) return invalid
      data.url = target.href
    }
    await navigator.share(data)
    return 0
  })
