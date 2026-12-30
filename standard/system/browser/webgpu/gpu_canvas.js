  const gpuSurfaces = new WeakMap()
  function gpuCanvas(reader) {
    const node = mountedElement(reader.number())
    if (!(node instanceof HTMLCanvasElement)) throw invalid
    return node
  }
  host.web_graphics_gpu_canvas = operation(reader => {
    const canvas = gpuCanvas(reader), device = gpuDevice(reader), format = reader.text()
    const alphaMode = reader.flag() ? 'premultiplied' : 'opaque'
    const context = canvas.getContext('webgpu')
    if (!context) return unsupported
    gpuSurfaces.get(canvas)?.release()
    context.configure({ device, format, alphaMode })
    const { surfaces } = gpuStates.get(device)
    function release() {
      surfaces.delete(surface)
      detach()
      gpuSurfaces.delete(canvas)
      context.unconfigure()
    }
    const detach = onRemoval(canvas, release)
    const surface = { release, device, context }
    surfaces.add(surface)
    gpuSurfaces.set(canvas, surface)
    return 0
  })
  host.web_graphics_gpu_configuration = operation(reader => {
    const entry = gpuSurfaces.get(gpuCanvas(reader))
    if (!entry) return [unsigned(0)]
    if (!entry.context.getConfiguration) return unsupported
    return [unsigned(1), ...field(gpuProperties(entry.context.getConfiguration()))]
  })
  host.web_graphics_gpu_unconfigure = operation(reader => { gpuSurfaces.get(gpuCanvas(reader))?.release(); return 0 })

  host.web_graphics_gpu_canvases = operation(reader => {
    const { surfaces } = gpuStates.get(gpuDevice(reader))
    const parts = [unsigned(surfaces.size)]
    for (const { context } of surfaces) parts.push(unsigned(mount.identities.get(context.canvas)))
    return parts
  })
