  const gpuStates = new WeakMap()
  const devices = resources(4, device => {
    const state = gpuStates.get(device)
    for (const surface of state.surfaces) surface.release()
    for (const queue of state.errors) queue.stop(closed)
    state.objects.forEach(table => table.clear())
    device.destroy()
  })
  async function requestDevice(request, options = {}, requirements = {}) {
    if (!globalThis.navigator?.gpu) return unsupported
    const adapter = await navigator.gpu.requestAdapter(options)
    if (!adapter || request.stopped) return unavailable
    const device = await adapter.requestDevice(requirements)
    if (request.stopped) { device.destroy(); return closed }
    const id = devices.add(device)
    if (id < 0) { device.destroy(); return id }
    gpuStates.set(device, { adapter, surfaces: new Set(), errors: new Set(), objects: Array.from({ length: 10 }, () => new Map()) })
    device.lost.then(() => devices.close(id))
    return [unsigned(id)]
  }
  host.web_gpu_close_gpu = operation(reader => { devices.close(reader.number()); return 0 })
