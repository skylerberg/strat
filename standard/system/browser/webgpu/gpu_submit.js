  host.web_async_graphics_gpu_submit = pending(async reader => {
    const device = gpuDevice(reader)
    const { objects } = gpuStates.get(device)
    const [buffers, textures, samplers, shaders, pipelines, groups, groupLayouts, pipelineLayouts] = objects
    const { number, text, flag } = reader
    function get(table) { return gpuResource(table, number()) }
    function create(table, build) {
      const id = number()
      if (table.has(id)) throw invalid
      if (table.size >= 1024) throw overflow
      table.set(id, build())
    }
    function list(read) {
      const length = number()
      if (length > 256) throw tooLarge
      return Array.from({ length }, read)
    }
    function binding() {
      const kind = number(), binding = number()
      if (kind === $$webgpuBinding.Buffer$$) return { binding, resource: { buffer: get(buffers), offset: number(), size: number() } }
      if (kind === $$webgpuBinding.Texture$$) return { binding, resource: get(textures).createView() }
      if (kind === $$webgpuBinding.Sampler$$) return { binding, resource: get(samplers) }
      throw invalid
    }
    function layout() {
      const arrayStride = number(), stepMode = flag() ? 'instance' : 'vertex'
      const attributes = list(() => ({ format: text(), offset: number(), shaderLocation: number() }))
      return { arrayStride, stepMode, attributes }
    }
    function layoutEntry() {
      const kind = number(), binding = number(), visibility = number(), type = text()
      if (kind === $$webgpuBindingLayout.Buffer$$) return { binding, visibility, buffer: { type } }
      if (kind === $$webgpuBindingLayout.Texture$$) return { binding, visibility, texture: { sampleType: type } }
      if (kind !== $$webgpuBindingLayout.Sampler$$) throw invalid
      return { binding, visibility, sampler: { type } }
    }
    function bind(pass, pipeline) {
      pass.setPipeline(pipeline)
      const slots = number()
      if (slots > 16) throw invalid
      for (let i = 0; i < slots; i++) pass.setBindGroup(number(), get(groups))
    }
    function dispatch() {
      const command = number()
      switch (command) {
        case $$webgpuCommand.Buffer$$: create(buffers, () => device.createBuffer({ size: number(), usage: number() })); break
        case $$webgpuCommand.Write$$: device.queue.writeBuffer(get(buffers), number(), reader.data()); break
        case $$webgpuCommand.Copy$$: {
          const encoder = device.createCommandEncoder()
          encoder.copyBufferToBuffer(get(buffers), number(), get(buffers), number(), number())
          device.queue.submit([encoder.finish()])
          break
        }
        case $$webgpuCommand.Texture$$: create(textures, () => device.createTexture({ size: [number(), number()], format: text(), usage: number() })); break
        case $$webgpuCommand.WriteTexture$$: {
          const texture = get(textures), size = [number(), number()], bytesPerRow = number()
          device.queue.writeTexture({ texture }, reader.data(), { bytesPerRow }, size)
          break
        }
        case $$webgpuCommand.Sampler$$: create(samplers, () => {
          const filter = flag() ? 'linear' : 'nearest', mode = flag() ? 'repeat' : 'clamp-to-edge'
          return device.createSampler({ minFilter: filter, magFilter: filter, addressModeU: mode, addressModeV: mode })
        }); break
        case $$webgpuCommand.Shader$$: create(shaders, () => device.createShaderModule({ code: text() })); break
        case $$webgpuCommand.Compute$$: create(pipelines, () => device.createComputePipeline({
          compute: { module: get(shaders), entryPoint: text() }, layout: flag() ? get(pipelineLayouts) : 'auto'
        })); break
        case $$webgpuCommand.Render$$: create(pipelines, () => {
          const module = get(shaders), vertex = text(), fragment = text(), format = text(), topology = text()
          return device.createRenderPipeline({
            vertex: { module, entryPoint: vertex, buffers: list(layout) }, layout: flag() ? get(pipelineLayouts) : 'auto',
            fragment: { module, entryPoint: fragment, targets: [{ format }] }, primitive: { topology }
          })
        }); break
        case $$webgpuCommand.Bind$$: create(groups, () => device.createBindGroup({
          layout: get(pipelines).getBindGroupLayout(number()), entries: list(binding)
        })); break
        case $$webgpuCommand.Dispatch$$: {
          const encoder = device.createCommandEncoder(), pass = encoder.beginComputePass()
          bind(pass, get(pipelines))
          pass.dispatchWorkgroups(number(), number(), number())
          pass.end()
          device.queue.submit([encoder.finish()])
          break
        }
        case $$webgpuCommand.Draw$$: {
          const pipeline = get(pipelines)
          const slots = list(() => [number(), get(groups)])
          let texture
          if (flag()) {
            const surface = gpuSurfaces.get(gpuCanvas(reader))
            if (surface?.device !== device) throw invalid
            texture = surface.context.getCurrentTexture()
          } else texture = get(textures)
          const encoder = device.createCommandEncoder()
          const pass = encoder.beginRenderPass({ colorAttachments: [{
            view: texture.createView(), loadOp: 'clear', storeOp: 'store', clearValue: [0, 0, 0, 0]
          }] })
          pass.setPipeline(pipeline)
          for (const [slot, group] of slots) pass.setBindGroup(slot, group)
          list(() => get(buffers)).forEach((buffer, index) => pass.setVertexBuffer(index, buffer))
          pass.draw(number(), number())
          pass.end()
          device.queue.submit([encoder.finish()])
          break
        }
        case $$webgpuCommand.Label$$: get(objects[number()]).label = text(); break
        case $$webgpuCommand.Release$$: {
          const table = objects[number()], id = number()
          gpuResource(table, id).destroy?.()
          table.delete(id)
          break
        }
        case $$webgpuCommand.CopyBitmap$$: device.queue.copyExternalImageToTexture({ source: getBitmap(number()) },
          { texture: get(textures) }, [number(), number()]); break
        case $$webgpuCommand.GroupLayout$$: create(groupLayouts, () => device.createBindGroupLayout({ entries: list(layoutEntry) })); break
        case $$webgpuCommand.PipelineLayout$$: create(pipelineLayouts, () => device.createPipelineLayout({ bindGroupLayouts: list(() => get(groupLayouts)) })); break
        case $$webgpuCommand.CopyTexture$$: {
          const encoder = device.createCommandEncoder()
          encoder.copyTextureToBuffer({ texture: get(textures) }, { buffer: get(buffers), bytesPerRow: number() }, [number(), number()])
          device.queue.submit([encoder.finish()])
          break
        }
        default: throw invalid
      }
    }
    function getBitmap(id) {
      const bitmap = bitmaps.get(id)
      if (!bitmap) throw closed
      return bitmap
    }
    const count = number()
    if (count > 65536) return tooLarge
    device.pushErrorScope('validation')
    let failure
    try {
      for (let index = 0; index < count; index++) dispatch()
    } catch (error) { failure = webError(error) }
    const error = await device.popErrorScope()
    if (failure) return failure
    return error ? [unsigned(1), ...field(error.message)] : [unsigned(0)]
  })
