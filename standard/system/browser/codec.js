  const invalid = -4, unsupported = -5, unavailable = -6, overflow = -7, closed = -8, busy = -9
  const utf8 = new TextEncoder()
  const decodeText = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
  function input(address, length) {
    const bytes = view(address, length)
    let position = 0
    function number() {
      let value = 0
      for (let shift = 0; shift <= 28 && position < bytes.length; shift += 7) {
        const byte = bytes[position++]
        value += (byte & 127) * 2 ** shift
        if (byte < 128 && value <= 0xffffffff) return value
      }
      throw new RangeError('Invalid unsigned integer')
    }
    function data() {
      const size = number()
      const start = position
      position += size
      if (position > bytes.length) throw new RangeError('Truncated bytes')
      return bytes.subarray(start, position)
    }
    function flag() {
      const value = number()
      if (value > 1) throw new RangeError('Invalid boolean')
      return Boolean(value)
    }
    return { number, flag, data, text: () => decodeText.decode(data()), done: () => position === bytes.length }
  }
  function unsigned(value) {
    const bytes = []
    while (value >= 128) {
      bytes.push(value % 128 + 128)
      value >>>= 7
    }
    bytes.push(value)
    return Uint8Array.from(bytes)
  }
  function doubles(...values) {
    const data = new DataView(new ArrayBuffer(values.length * 8))
    values.forEach((value, index) => data.setFloat64(index * 8, value, true))
    return new Uint8Array(data.buffer)
  }
  function field(value) {
    const bytes = typeof value === 'string' ? utf8.encode(value) : value
    return [unsigned(bytes.length), bytes]
  }
  function supply(task, parts) {
    if (typeof parts === 'number') return parts
    const size = parts.reduce((total, bytes) => total + bytes.length, 0)
    if (size > 0x7fffffff) return -2
    task.chunks = parts
    task.received = size
    return size
  }
