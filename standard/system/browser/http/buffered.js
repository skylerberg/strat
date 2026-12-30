  host.web_async_http_fetch_request = runtime.suspend(async (address, length, body, size, limit, timeout) => {
    try { return download(httpRequest(address, length, body, size), limit, timeout, response => headerFields(response.headers)) }
    catch { return invalid }
  }, -3)
