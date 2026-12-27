  host.web_async_animation_next_frame = runtime.suspend(async () => {
    if (!globalThis.requestAnimationFrame) return unsupported
    const task = active
    return new Promise(resolve => {
      const frame = requestAnimationFrame(time => resolve(supply(task, [doubles(time)])))
      task.cancel = () => {
        cancelAnimationFrame(frame)
        resolve(-3)
      }
    })
  }, -3)
