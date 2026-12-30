  host.web_clipboard_clipboard_supports = operation(reader => {
    if (!globalThis.ClipboardItem?.supports) return unsupported
    return [unsigned(+ClipboardItem.supports(reader.text()))]
  })
