  host.web_sound_playback_stats = operation(reader => {
    const stats = audioState(reader).context.playbackStats
    if (!stats) return unsupported
    return [doubles(stats.underrunDuration), unsigned(stats.underrunEvents),
      doubles(stats.totalDuration, stats.averageLatency, stats.minimumLatency, stats.maximumLatency)]
  })
  host.web_sound_reset_latency = operation(reader => {
    const stats = audioState(reader).context.playbackStats
    if (!stats?.resetLatency) return unsupported
    stats.resetLatency()
    return 0
  })
