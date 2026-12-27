  function selection(node, reader) {
    if (reader.flag()) {
      const drop = mount.drops.get(node)
      const ticket = reader.number()
      if (!drop || drop.ticket !== ticket) throw closed
      return drop.files
    }
    if (!(node instanceof HTMLInputElement) || !node.files) throw invalid
    return node.files
  }
  host.web_dom_selected_files = operation(reader => {
    const files = selection(mountedElement(reader.number()), reader)
    if (files.length > 256) return tooLarge
    const parts = [unsigned(files.length)]
    for (const file of files) {
      parts.push(...field(file.name), ...field(file.type), unsigned(file.size), doubles(file.lastModified))
    }
    return parts
  })
