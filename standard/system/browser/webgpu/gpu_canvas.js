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
      surfaces.delete(release)
      detach()
      gpuSurfaces.delete(canvas)
      context.unconfigure()
    }
    const detach = onRemoval(canvas, release)
    surfaces.add(release)
    gpuSurfaces.set(canvas, { release, device, context })
    return 0
  })
  host.web_graphics_gpu_configuration = operation(reader => {
    const entry = gpuSurfaces.get(gpuCanvas(reader))
    if (!entry) return [unsigned(0)]
    if (!entry.context.getConfiguration) return unsupported
    return [unsigned(1), ...field(gpuProperties(entry.context.getConfiguration()))]
  })
  host.web_graphics_gpu_unconfigure = operation(reader => { gpuSurfaces.get(gpuCanvas(reader))?.release(); return 0 })
