  host.web_async_graphics_gpu_device = pending((reader, request) => {
    const powerPreference = reader.flag() ? reader.text() : undefined
    const forceFallbackAdapter = reader.flag(), features = reader.number()
    if (features > 128) return tooLarge
    const requiredFeatures = Array.from({ length: features }, reader.text)
    const requiredLimits = Object.create(null)
    const count = reader.number()
    if (count > 128) return tooLarge
    for (let i = 0; i < count; i++) requiredLimits[reader.text()] = reader.number()
    return requestDevice(request, { powerPreference, forceFallbackAdapter }, { requiredFeatures, requiredLimits })
  })
  host.web_async_graphics_gpu_sync = pending(async reader => {
    await gpuDevice(reader).queue.onSubmittedWorkDone()
    return 0
  })
  host.web_async_graphics_gpu_lost = pending(async reader => {
    const loss = await gpuDevice(reader).lost
    return [...field(loss.reason), ...field(loss.message)]
  })
  host.web_async_graphics_gpu_read = pending(async (reader, request) => {
    const device = gpuDevice(reader)
    const source = gpuResource(gpuStates.get(device).objects[0], reader.number())
    const offset = reader.number(), size = reader.number()
    if (!size || offset % 4 || size % 4 || offset + size > source.size || !(source.usage & GPUBufferUsage.COPY_SRC)) return invalid
    if (size > 16777216) return tooLarge
    const result = device.createBuffer({ size, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST })
    request.cancelWith(() => result.destroy())
    try {
      const encoder = device.createCommandEncoder()
      encoder.copyBufferToBuffer(source, offset, result, 0, size)
      device.queue.submit([encoder.finish()])
      await result.mapAsync(GPUMapMode.READ)
      return field(new Uint8Array(result.getMappedRange()).slice())
    } finally { result.destroy() }
  })
