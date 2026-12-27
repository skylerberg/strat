  host.web_audio_record_capture = operation(reader => {
    const node = mountedElement(reader.number())
    if (!captures.has(node) || !node.srcObject) return unavailable
    return recordStream(reader, node.srcObject, close => onRemoval(node, close))
  })
