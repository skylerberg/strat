  host.web_timing_observe_performance = operation(reader => {
    const type = timingKinds[reader.number()], buffered = reader.flag()
    if (!globalThis.PerformanceObserver?.supportedEntryTypes.includes(type)) return unsupported
    return subscribeTo(queue => {
      const observer = new PerformanceObserver(list => {
        try { queue.push([unsigned(6), ...timeline(list.getEntries(), 256)]) }
        catch { queue.stop(overflow) }
      })
      observer.observe({ type, buffered })
      return () => observer.disconnect()
    })
  })
