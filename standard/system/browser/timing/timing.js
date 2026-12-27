  const timingKinds = ['mark', 'measure', 'resource', 'navigation', 'paint', 'longtask', 'event',
    'largest-contentful-paint', 'layout-shift']
  function timingName(reader) {
    const name = reader.text()
    if (!name || name.length > 1024) throw invalid
    return name
  }
  host.web_timing_performance_now = () => globalThis.performance ? supply(active, [doubles(performance.now())]) : unsupported
  host.web_timing_mark = operation(reader => {
    if (!globalThis.performance?.mark) return unsupported
    performance.mark(timingName(reader))
    return 0
  })
  host.web_timing_measure_between = operation(reader => {
    if (!globalThis.performance?.measure) return unsupported
    const entry = performance.measure(timingName(reader), timingName(reader), timingName(reader))
    return [doubles(entry.duration)]
  })
  host.web_timing_clear_timing = operation(reader => {
    if (!globalThis.performance) return unsupported
    const kind = reader.number(), name = timingName(reader)
    if (kind === 0) performance.clearMarks(name)
    else if (kind === 1) performance.clearMeasures(name)
    else return invalid
    return 0
  })
