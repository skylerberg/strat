  host.web_async_gpu_request_gpu = suspendOperation(async request => {
    if (!globalThis.navigator?.gpu) return unsupported
    const adapter = await navigator.gpu.requestAdapter()
    if (!adapter || request.stopped) return unavailable
    const device = await adapter.requestDevice()
    if (request.stopped) { device.destroy(); return closed }
    const id = devices.add(device)
    if (id < 0) { device.destroy(); return id }
    device.lost.then(() => devices.close(id))
    return [unsigned(id)]
  })
  host.web_async_gpu_compute_gpu = pending(async (reader, request) => {
    const device = devices.get(reader.number())
    if (!device) return closed
    const code = reader.text(), bytes = reader.data(), groups = reader.number()
    if (!groups || groups > device.limits.maxComputeWorkgroupsPerDimension || !bytes.length || bytes.length % 4) return invalid
    if (bytes.length > 16777216) return tooLarge
    const data = bytes.slice()
    const pipeline = await device.createComputePipelineAsync({
      layout: 'auto', compute: { module: device.createShaderModule({ code }), entryPoint: 'main' }
    })
    if (request.stopped) return closed
    const size = data.length
    const buffer = device.createBuffer({ size, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST | GPUBufferUsage.COPY_SRC })
    let result
    try {
      result = device.createBuffer({ size, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST })
      device.queue.writeBuffer(buffer, 0, data)
      const encoder = device.createCommandEncoder()
      const pass = encoder.beginComputePass()
      pass.setPipeline(pipeline)
      pass.setBindGroup(0, device.createBindGroup({
        layout: pipeline.getBindGroupLayout(0), entries: [{ binding: 0, resource: { buffer } }]
      }))
      pass.dispatchWorkgroups(groups)
      pass.end()
      encoder.copyBufferToBuffer(buffer, 0, result, 0, size)
      device.queue.submit([encoder.finish()])
      await result.mapAsync(GPUMapMode.READ)
      return field(new Uint8Array(result.getMappedRange()).slice())
    } finally {
      result?.destroy()
      buffer.destroy()
    }
  })
  host.web_async_gpu_render_gpu = pending(async (reader, request) => {
    const device = devices.get(reader.number())
    if (!device) return closed
    const node = request.element(reader.number()), code = reader.text(), vertexCount = reader.number()
    if (!(node instanceof HTMLCanvasElement) || !vertexCount) return invalid
    const context = node.getContext('webgpu')
    if (!context) return unsupported
    const format = navigator.gpu.getPreferredCanvasFormat()
    const module = device.createShaderModule({ code })
    const pipeline = await device.createRenderPipelineAsync({
      layout: 'auto', vertex: { module, entryPoint: 'vertex' },
      fragment: { module, entryPoint: 'fragment', targets: [{ format }] }
    })
    if (request.stopped) return closed
    context.configure({ device, format })
    const encoder = device.createCommandEncoder()
    const pass = encoder.beginRenderPass({ colorAttachments: [{
      view: context.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store', clearValue: [0, 0, 0, 0]
    }] })
    pass.setPipeline(pipeline)
    pass.draw(vertexCount)
    pass.end()
    device.queue.submit([encoder.finish()])
    return 0
  })
