  function customEventDetail(reader) {
    switch (reader.number()) {
      case $$browserCustomDetail.Empty$$: return null
      case $$browserCustomDetail.Text$$: return reader.text()
      case $$browserCustomDetail.Bytes$$: return reader.data().slice()
      case $$browserCustomDetail.Json$$: return JSON.parse(reader.text())
      default: throw invalid
    }
  }
  function customEventFields(detail) {
    if (detail == null) return [unsigned(8), unsigned($$browserCustomDetail.Empty$$)]
    if (typeof detail === 'string') return [unsigned(8), unsigned($$browserCustomDetail.Text$$), ...field(detail)]
    if (detail instanceof Uint8Array) return [unsigned(8), unsigned($$browserCustomDetail.Bytes$$), ...field(detail.slice())]
    try {
      const text = JSON.stringify(detail)
      if (text !== undefined) return [unsigned(8), unsigned($$browserCustomDetail.Json$$), ...field(text)]
    } catch {}
    return [unsigned(0)]
  }
