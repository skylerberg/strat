  const animations = resources(256, entry => {
    entry.detach?.()
    for (const close of entry.waits) close()
    entry.animation.cancel()
  })
  function animationEntry(reader) {
    const entry = animations.get(reader.number())
    if (!entry) throw closed
    return entry
  }
  host.web_motion_animate = operation(reader => {
    const node = mountedElement(reader.number())
    if (!node.animate) return unsupported
    const count = reader.number()
    if (!count || count > 1024) return invalid
    const frames = Array.from({ length: count }, () => {
      const frame = Object.create(null)
      frame.offset = reader.double()
      const size = reader.number()
      if (size > 256) throw tooLarge
      for (let i = 0; i < size; i++) {
        const property = reader.text(), value = reader.text()
        if (!localStyle(value) || !CSS.supports(property, value)) throw invalid
        const key = property.startsWith('--') ? property : property.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase())
        if (['easing', 'composite', 'offset'].includes(key)) throw invalid
        frame[key] = value
      }
      frame.easing = reader.text()
      return frame
    })
    const duration = reader.double(), delay = reader.double(), iterations = reader.double()
    const fill = ['none', 'forwards', 'backwards', 'both'][reader.number()]
    const direction = ['normal', 'reverse', 'alternate', 'alternate-reverse'][reader.number()]
    const animation = node.animate(frames, { duration, delay, iterations, fill, direction, easing: reader.text() })
    const entry = { animation, waits: new Set() }
    const id = animations.add(entry)
    if (id < 0) { animation.cancel(); return id }
    entry.detach = onRemoval(node, () => animations.close(id))
    return [unsigned(id)]
  })
  host.web_motion_control_animation = operation(reader => {
    const { animation } = animationEntry(reader)
    switch (reader.number()) {
      case $$browserPlaybackCommand.Play$$: animation.play(); break
      case $$browserPlaybackCommand.Pause$$: animation.pause(); break
      case $$browserPlaybackCommand.Reverse$$: animation.reverse(); break
      case $$browserPlaybackCommand.Finish$$: animation.finish(); break
      case $$browserPlaybackCommand.Cancel$$: animation.cancel(); break
      case $$browserPlaybackCommand.Seek$$: animation.currentTime = reader.double(); break
      case $$browserPlaybackCommand.Rate$$: animation.updatePlaybackRate(reader.double()); break
      case $$browserPlaybackCommand.Commit$$:
        if (!animation.commitStyles) return unsupported
        animation.commitStyles()
        break
      default: return invalid
    }
    return 0
  })
  host.web_motion_animation_time = operation(reader => {
    const time = animationEntry(reader).animation.currentTime
    return time === null ? [unsigned(0)] : [unsigned(1), doubles(time)]
  })
  host.web_motion_release_animation = operation(reader => { animations.close(reader.number()); return 0 })
