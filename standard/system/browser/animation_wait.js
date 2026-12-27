  host.web_async_motion_animation_finished = pending(async (reader, request) => {
    const entry = animationEntry(reader)
    entry.waits.add(request.close)
    request.cancelWith(() => entry.waits.delete(request.close))
    try {
      await entry.animation.finished
      return 0
    } finally { entry.waits.delete(request.close) }
  })
