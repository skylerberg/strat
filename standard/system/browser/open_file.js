  host.web_dom_open_file = (address, length) => {
    try {
      const reader = input(address, length)
      const node = mountedElement(reader.number())
      const file = selection(node, reader)[reader.number()]
      return file ? storeBlob(file, node) : invalid
    } catch (error) { return webError(error) }
  }
