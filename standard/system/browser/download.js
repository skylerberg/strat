  async function download(target, limit, timeout, headers) {
    const task = active
    const body = fetchBody(BigInt(limit >>> 0), timeout)
    task.cancel = () => body.stop(-3)
    try {
      const response = await body.open(target)
      const metadata = headers?.(response)
      const { parts, size } = await collectBody(body)
      body.stop(0)
      task.headers = metadata
      task.chunks = parts
      task.received = size
      return response.status
    } catch (error) {
      const code = fetchFailure(body, error)
      body.stop(code)
      return code
    }
  }
