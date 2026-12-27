  async function download(target, limit, timeout, headers) {
    const request = active
    request.headers = undefined
    const controller = new AbortController()
    let remaining = timeout >>> 0
    let timer
    function countdown() {
      const delay = Math.min(remaining, 0x7fffffff)
      remaining -= delay
      timer = setTimeout(remaining ? countdown : () => controller.abort(), delay)
    }
    countdown()
    request.cancel = () => controller.abort()
    try {
      const response = await fetch(target, { signal: controller.signal })
      const metadata = headers?.(response)
      if (headers && !metadata) {
        controller.abort()
        return -2
      }
      const parts = []
      let size = 0
      if (response.body) {
        const reader = response.body.getReader()
        for (;;) {
          const { value, done } = await reader.read()
          if (done) break
          if (value.length > (limit >>> 0) - size) {
            controller.abort()
            return -2
          }
          size += value.length
          parts.push(value)
        }
      }
      request.headers = metadata
      request.chunks = parts
      request.received = size
      return response.status
    } catch (error) {
      if (controller.signal.aborted) return request.cancelled ? -3 : -1
      if (error instanceof TypeError) return 0
      throw error
    } finally {
      clearTimeout(timer)
    }
  }
