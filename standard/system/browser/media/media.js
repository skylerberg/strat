  function mediaElement(reader) {
    const node = mountedElement(reader.number())
    if (!(node instanceof HTMLMediaElement)) throw invalid
    return node
  }
  host.web_dom_media_control = operation(reader => {
    const node = mediaElement(reader)
    switch (reader.number()) {
      case $$mediaCommand.Pause$$: node.pause(); break
      case $$mediaCommand.Load$$: node.load(); break
      case $$mediaCommand.Seek$$: node.currentTime = reader.double(); break
      case $$mediaCommand.Volume$$: node.volume = reader.double(); break
      case $$mediaCommand.Muted$$: node.muted = reader.flag(); break
      case $$mediaCommand.Rate$$: node.playbackRate = reader.double(); break
      case $$mediaCommand.Loop$$: node.loop = reader.flag(); break
      case $$mediaCommand.Controls$$: node.controls = reader.flag(); break
      case $$mediaCommand.Captions$$: {
        const index = reader.flag() ? reader.number() : -1
        if (index >= node.textTracks.length) return invalid
        for (let i = 0; i < node.textTracks.length; i++) node.textTracks[i].mode = i === index ? 'showing' : 'disabled'
        break
      }
      default: return invalid
    }
    return 0
  })
  host.web_dom_playback = operation(reader => {
    const node = mediaElement(reader)
    return [doubles(node.currentTime, node.duration, node.volume, node.playbackRate),
      unsigned(+node.muted), unsigned(+node.paused), unsigned(+node.ended),
      unsigned(node.readyState), unsigned(node.videoWidth ?? 0), unsigned(node.videoHeight ?? 0)]
  })
