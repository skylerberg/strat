  function surface(reader) {
    const node = mountedElement(reader.number())
    if (!(node instanceof HTMLCanvasElement)) throw invalid
    return node
  }
  function region(reader) {
    const x = reader.number(), y = reader.number(), width = reader.number(), height = reader.number()
    if (!width || !height || x + width > 0x7fffffff || y + height > 0x7fffffff) throw invalid
    if (width * height > 16777216) throw tooLarge
    return [x, y, width, height]
  }
