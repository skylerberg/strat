  host.web_graphics_watch_gpu_errors = operation(reader => {
    const device = gpuDevice(reader), { errors } = gpuStates.get(device)
    return subscribeTo(queue => {
      function report(event) {
        const { error } = event
        queue.push([unsigned(11), ...field(error.constructor.name), ...field(error.message)])
      }
      device.addEventListener('uncapturederror', report)
      errors.add(queue)
      return () => {
        device.removeEventListener('uncapturederror', report)
        errors.delete(queue)
      }
    })
  })
