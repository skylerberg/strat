  const offscreens = resources(32, node => { node.width = node.height = 0 })
  host.web_gpu_offscreen = operation(reader => {
    if (!globalThis.OffscreenCanvas) return unsupported
    const width = reader.number(), height = reader.number()
    if (!width || !height) return invalid
    if (width * height > 16777216) return tooLarge
    const id = offscreens.add(new OffscreenCanvas(width, height))
    return id < 0 ? id : [unsigned(id)]
  })
  host.web_gpu_draw_offscreen = operation(reader => {
    const node = offscreens.get(reader.number())
    if (!node) return closed
    return drawCommands(node.getContext('2d'), reader)
  })
  host.web_gpu_snapshot = operation(reader => {
    const node = offscreens.get(reader.number())
    return node ? storeBitmap(node.transferToImageBitmap()) : closed
  })
  host.web_gpu_close_offscreen = operation(reader => { offscreens.close(reader.number()); return 0 })
