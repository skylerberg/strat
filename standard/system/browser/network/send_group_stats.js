  host.web_async_wt_send_group_stats = pending(async reader => {
    const entry = sendGroups.get(reader.number())
    if (!entry) return closed
    if (!entry.group.getStats) return unsupported
    const stats = await entry.group.getStats()
    const counts = [stats.bytesWritten, stats.bytesSent, stats.bytesAcknowledged]
    if (!counts.every(number => Number.isSafeInteger(number) && number >= 0)) return unavailable
    return counts.map(unsigned)
  })
