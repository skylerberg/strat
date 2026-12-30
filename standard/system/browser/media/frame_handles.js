  const mediaFrames = resources(128, frame => frame.close())
  function frameId(frame) {
    const id = mediaFrames.add(frame)
    if (id < 0) { frame.close(); throw id }
    return id
  }
  function getFrame(reader) {
    const frame = mediaFrames.get(reader.number())
    if (!frame) throw closed
    return frame
  }
