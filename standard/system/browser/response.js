  host.web_response_size = () => active.received
  host.web_read_response = (address, start, size) => {
    const chunks = active.headers ?? active.chunks
    const received = active.headers ? chunks.reduce((total, part) => total + part.length, 0) : active.received
    if ((size >>> 0) !== received) throw new RangeError('Response length')
    const target = view(Number(address) + Number(start), received)
    let offset = 0
    for (const part of chunks) {
      target.set(part, offset)
      offset += part.length
    }
    if (active.headers) active.headers = undefined
    else active.chunks = undefined
  }
  host.web_http_headers = () => {
    return active.headers.reduce((size, bytes) => size + bytes.length, 0)
  }
