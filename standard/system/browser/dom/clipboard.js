  const presentations = ['unspecified', 'inline', 'attachment']
  function clipboardBlob(mime, bytes) {
    const type = mime.startsWith('web ') ? mime.slice(4) : mime
    return new Blob([bytes], { type })
  }
  async function publishClipboard(clipboard, items) {
    if (!clipboard?.write || !globalThis.ClipboardItem) return unsupported
    await clipboard.write(items.map(({ representations, presentationStyle }) =>
      new ClipboardItem(representations, { presentationStyle })))
    return 0
  }
  host.web_async_clipboard_read_clipboard = pending(async (reader, request) => {
    const clipboard = globalThis.navigator?.clipboard
    const format = reader.number(), limit = reader.number()
    if (!clipboard) return unsupported
    if (!format) {
      if (!clipboard.readText) return unsupported
      const text = await clipboard.readText()
      if (request.stopped) return closed
      if (text.length > limit) return tooLarge
      const bytes = utf8.encode(text)
      return bytes.length > limit ? tooLarge : [unsigned(format), ...field(bytes)]
    }
    if (!clipboard.read) return unsupported
    const mime = format === 1 ? 'text/html' : 'image/png'
    const item = (await clipboard.read()).find(item => item.types.includes(mime))
    if (!item) return unavailable
    if (request.stopped) return closed
    return [unsigned(format), ...await blobBytes(await item.getType(mime), limit)]
  })
  host.web_async_clipboard_write_clipboard = pending(async reader => {
    const clipboard = globalThis.navigator?.clipboard
    if (!clipboard) return unsupported
    const format = reader.number()
    if (!format) {
      if (!clipboard.writeText) return unsupported
      await clipboard.writeText(reader.text())
      return 0
    }
    const mime = format === 1 ? 'text/html' : 'image/png'
    return publishClipboard(clipboard, [{ representations: { [mime]: clipboardBlob(mime, reader.data()) } }])
  })
  host.web_async_clipboard_read_clipboard_items = pending(async (reader, request) => {
    const clipboard = globalThis.navigator?.clipboard
    if (!clipboard?.read) return unsupported
    const count = reader.number()
    if (count > 256) return tooLarge
    const unsanitized = Array.from({ length: count }, reader.text)
    let remaining = reader.number()
    const items = await clipboard.read({ unsanitized })
    const parts = [unsigned(items.length)]
    for (const item of items) {
      const style = presentations.indexOf(item.presentationStyle ?? 'unspecified')
      if (style < 0) return unsupported
      parts.push(unsigned(style), unsigned(item.types.length))
      for (const mime of item.types) {
        if (request.stopped) return closed
        const blob = await item.getType(mime)
        if (request.stopped) return closed
        parts.push(...field(mime), ...await blobBytes(blob, remaining))
        remaining -= blob.size
      }
    }
    return parts
  })
  host.web_async_clipboard_write_clipboard_items = pending(reader => {
    const items = []
    for (let count = reader.number(); count; count--) {
      const presentationStyle = presentations[reader.number()]
      const representations = Object.create(null)
      const length = reader.number()
      if (!length || !presentationStyle) return invalid
      for (let i = 0; i < length; i++) {
        const mime = reader.text()
        if (!mime || Object.hasOwn(representations, mime)) return invalid
        representations[mime] = clipboardBlob(mime, reader.data())
      }
      items.push({ representations, presentationStyle })
    }
    return publishClipboard(globalThis.navigator?.clipboard, items)
  })
