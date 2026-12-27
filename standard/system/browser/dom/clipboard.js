  host.web_async_clipboard_read_clipboard = pending(async (reader, request) => {
    const clipboard = globalThis.navigator?.clipboard
    const format = reader.number(), limit = reader.number()
    if (!clipboard) return unsupported
    if (!format) {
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
    if (!format) await clipboard.writeText(reader.text())
    else {
      if (!clipboard.write || !globalThis.ClipboardItem) return unsupported
      const type = format === 1 ? 'text/html' : 'image/png'
      const blob = new Blob([reader.data()], { type })
      await clipboard.write([new ClipboardItem({ [type]: blob })])
    }
    return 0
  })
