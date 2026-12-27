  function inspectNode(read) {
    return (address, length) => {
      if (!mount) return closed
      const node = mount.nodes.get(input(address, length).number())
      return node?.nodeType === 1 && mount.root.contains(node) ? supply(active, read(node)) : invalid
    }
  }
  host.web_dom_read_value = inspectNode(node => typeof node.value === 'string' ? field(node.value) : invalid)
  host.web_dom_read_checked = inspectNode(node => typeof node.checked === 'boolean' ? [unsigned(+node.checked)] : invalid)
  host.web_dom_measure = inspectNode(node => {
    const { x, y, width, height } = node.getBoundingClientRect()
    return [doubles(x, y, width, height)]
  })
  host.web_dom_viewport = () => globalThis.window ? supply(active, [doubles(innerWidth, innerHeight, scrollX, scrollY)]) : unsupported
