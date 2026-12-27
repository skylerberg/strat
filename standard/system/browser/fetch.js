  function after(milliseconds, expire) {
    let remaining = milliseconds >>> 0, timer
    function schedule() {
      const delay = Math.min(remaining, 0x7fffffff)
      remaining -= delay
      timer = setTimeout(remaining ? schedule : expire, delay)
    }
    schedule()
    return () => clearTimeout(timer)
  }
  function fetchBody(limit, total, release) {
    const controller = new AbortController()
    let reader, failure, clearWait, clearTotal
    function stop(code) {
      if (failure !== undefined) return
      failure = code
      clearWait?.()
      clearTotal?.()
      release?.()
      if (code) controller.abort()
      if (reader) {
        if (code) reader.cancel().catch(() => {})
        reader.releaseLock()
        reader = undefined
      }
    }
    function timeout() { stop(-1) }
    if (total !== undefined) clearTotal = after(total, timeout)
    async function open(target, headersTimeout) {
      if (headersTimeout !== undefined) clearWait = after(headersTimeout, timeout)
      const response = await fetch(target, { signal: controller.signal })
      clearWait?.()
      if (failure !== undefined) throw failure
      reader = response.body?.getReader()
      return response
    }
    async function next(idle) {
      if (failure !== undefined) throw failure
      if (!reader) return null
      if (idle !== undefined) clearWait = after(idle, timeout)
      for (;;) {
        const { value, done } = await reader.read()
        if (failure !== undefined) throw failure
        if (done) {
          clearWait?.()
          return null
        }
        if (!value.length) continue
        clearWait?.()
        if (limit !== undefined) {
          limit -= BigInt(value.length)
          if (limit < 0n) throw -2
        }
        return value
      }
    }
    return { open, next, stop, get failure() { return failure } }
  }
  function fetchFailure(body, error) {
    return body.failure ?? (typeof error === 'number' ? error : -11)
  }
