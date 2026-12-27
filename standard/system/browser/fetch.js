  function fetchBody(limit, total, release) {
    const controller = new AbortController()
    const body = readable(limit, total, code => {
      release?.()
      if (code) controller.abort()
    })
    body.open = async (target, headersTimeout) => {
      body.wait(headersTimeout)
      const response = await fetch(target, { signal: controller.signal })
      body.attach(response.body)
      return response
    }
    return body
  }
  function fetchFailure(body, error) {
    return body.failure ?? (typeof error === 'number' ? error : -11)
  }
