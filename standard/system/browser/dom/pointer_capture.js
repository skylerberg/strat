  host.web_dom_has_pointer_capture = operation(reader => {
    const node = mountedElement(reader.number())
    return node.hasPointerCapture ? [unsigned(+node.hasPointerCapture(reader.number()))] : unsupported
  })
