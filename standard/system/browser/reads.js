  function inspectNode(read) {
    return operation(reader => read(mountedElement(reader.number())))
  }
  host.web_dom_read_value = inspectNode(node => typeof node.value === 'string' ? field(node.value) : invalid)
  host.web_dom_read_checked = inspectNode(node => typeof node.checked === 'boolean' ? [unsigned(+node.checked)] : invalid)
  host.web_dom_measure = inspectNode(node => {
    const { x, y, width, height } = node.getBoundingClientRect()
    return [doubles(x, y, width, height)]
  })
  host.web_dom_viewport = () => globalThis.window ? supply(active, [doubles(innerWidth, innerHeight, scrollX, scrollY)]) : unsupported
