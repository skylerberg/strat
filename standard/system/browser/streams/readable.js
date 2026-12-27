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
  function readable(limit, total, release) {
    let reader, failure, clearWait, clearTotal
    function stop(code) {
      if (failure !== undefined) return
      failure = code
      clearWait?.()
      clearTotal?.()
      release?.(code)
      if (reader) {
        if (code) reader.cancel().catch(() => {})
        reader.releaseLock()
        reader = undefined
      }
    }
    function timeout() { stop(-1) }
    if (total !== undefined) clearTotal = after(total, timeout)
    function attach(stream) {
      if (failure !== undefined) throw failure
      reader = stream?.getReader()
      clearWait?.()
    }
    function wait(milliseconds) {
      if (milliseconds !== undefined) clearWait = after(milliseconds, timeout)
    }
    async function next(idle) {
      if (failure !== undefined) throw failure
      if (!reader) return null
      wait(idle)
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
    return { attach, wait, next, stop, get failure() { return failure } }
  }
