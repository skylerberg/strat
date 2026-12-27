  host.web_async_http_open = runtime.suspend(async (address, length, content, size, bounded, limit, headers, idle, deadline, total) => {
    let request
    try { request = httpRequest(address, length, content, size) }
    catch { return invalid }
    const task = active
    const entry = { idle, reading: false, ioError: -11 }
    const body = entry.body = fetchBody(bounded ? BigInt.asUintN(64, limit) : undefined,
      deadline ? total : undefined, () => clearTail(entry))
    const id = bodies.add(entry)
    if (id < 0) {
      body.stop(id)
      return id
    }
    task.cancel = () => bodies.close(id, -3)
    try {
      const response = await body.open(request, headers)
      if (body.failure !== undefined) throw body.failure
      task.cancel = undefined
      return supply(task, responseFields(response, id))
    } catch (error) {
      const code = fetchFailure(body, error)
      bodies.close(id, code)
      return code
    }
  }, -3)
