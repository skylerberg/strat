  function gpuDevice(reader) {
    const device = devices.get(reader.number())
    if (!device) throw closed
    return device
  }
  function gpuResource(table, id) {
    const value = table?.get(id)
    if (!value) throw invalid
    return value
  }
  function gpuProperties(object) {
    const result = {}
    for (const key in object) {
      const value = object[key]
      if (typeof value === 'number' || typeof value === 'string') result[key] = value
    }
    return JSON.stringify(result)
  }
  function gpuStrings(values) {
    const names = Array.from(values)
    return [unsigned(names.length), ...names.flatMap(field)]
  }
  host.web_graphics_gpu_info = operation(reader => {
    const device = gpuDevice(reader), { adapter } = gpuStates.get(device)
    const source = reader.flag() ? adapter : device
    return [...gpuStrings(source.features), ...field(gpuProperties(source.limits)), ...field(gpuProperties(adapter.info))]
  })
  host.web_graphics_gpu_format = () => globalThis.navigator?.gpu ? supply(active, field(navigator.gpu.getPreferredCanvasFormat())) : unsupported
  host.web_graphics_gpu_language_features = () => globalThis.navigator?.gpu?.wgslLanguageFeatures
    ? supply(active, gpuStrings(navigator.gpu.wgslLanguageFeatures)) : unsupported
  host.web_graphics_gpu_label = operation(reader => {
    const { objects } = gpuStates.get(gpuDevice(reader))
    return field(gpuResource(objects[reader.number()], reader.number()).label)
  })
