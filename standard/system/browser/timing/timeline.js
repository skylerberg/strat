  function timeline(entries, limit) {
    if (entries.length > Math.min(limit, 1024)) throw tooLarge
    const parts = [unsigned(entries.length)]
    let length = 0
    for (const entry of entries) {
      const kind = timingKinds.indexOf(entry.entryType)
      if (kind < 0) throw unsupported
      length += entry.name.length
      if (length > 262144) throw tooLarge
      parts.push(unsigned(kind), ...field(entry.name), doubles(entry.startTime, entry.duration))
      switch (entry.entryType) {
        case 'resource':
        case 'navigation':
          parts.push(unsigned(1), ...field(entry.initiatorType), ...field(entry.nextHopProtocol),
            unsigned(entry.transferSize), unsigned(entry.encodedBodySize), unsigned(entry.decodedBodySize),
            doubles(entry.fetchStart, entry.requestStart, entry.responseStart, entry.responseEnd))
          break
        case 'longtask':
          parts.push(unsigned(2), unsigned(entry.attribution.length))
          for (const source of entry.attribution) parts.push(...field(source.containerType))
          break
        case 'event':
          parts.push(unsigned(3), doubles(entry.processingStart, entry.processingEnd), unsigned(entry.interactionId ?? 0))
          break
        case 'layout-shift': parts.push(unsigned(4), doubles(entry.value), unsigned(+entry.hadRecentInput)); break
        default: parts.push(unsigned(0))
      }
    }
    return parts
  }
  host.web_timing_timing_entries = operation(reader => {
    const kind = reader.number()
    if (kind >= 5 || !globalThis.performance?.getEntriesByType) return unsupported
    return timeline(performance.getEntriesByType(timingKinds[kind]), reader.number())
  })
