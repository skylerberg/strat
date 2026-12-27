  async function collectBody(body) {
    const parts = []
    let size = 0
    for (;;) {
      const chunk = await body.next()
      if (!chunk) break
      parts.push(chunk.byteLength === chunk.buffer.byteLength ? chunk : chunk.slice())
      size += chunk.length
    }
    return { parts, size }
  }
