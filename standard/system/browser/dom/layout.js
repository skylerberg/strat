  host.web_edit_read_attribute = operation(reader => {
    const value = mountedElement(reader.number()).getAttribute(reader.text())
    return value === null ? [unsigned(0)] : [unsigned(1), ...field(value)]
  })
  host.web_edit_text_content = operation(reader => field(mountedNode(reader.number()).textContent))
  host.web_edit_computed_style = operation(reader =>
    field(getComputedStyle(mountedElement(reader.number())).getPropertyValue(reader.text())))
  host.web_edit_scroll_position = operation(reader => {
    const node = mountedElement(reader.number())
    return [doubles(node.scrollLeft, node.scrollTop, node.scrollWidth, node.scrollHeight, node.clientWidth, node.clientHeight)]
  })
  host.web_edit_scroll_to = operation(reader => {
    mountedElement(reader.number()).scrollTo({
      left: reader.double(), top: reader.double(), behavior: reader.flag() ? 'smooth' : 'instant',
    })
    return 0
  })
