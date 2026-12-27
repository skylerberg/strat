  const playing = new WeakSet()
  host.web_async_dom_play = pending(async (reader, request) => {
    const node = pendingElement(request, reader.number())
    if (!(node instanceof HTMLMediaElement)) return invalid
    request.cancelWith(() => node.pause())
    await node.play()
    if (!request.stopped && !playing.has(node)) {
      playing.add(node)
      onRemoval(node, () => {
        playing.delete(node)
        node.pause()
      })
    }
    return 0
  })
