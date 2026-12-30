  const invalid = -4, unsupported = -5, unavailable = -6, overflow = -7, closed = -8, busy = -9
  const utf8 = new TextEncoder()
  const decodeText = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
  function input(address, length, payload, size) {
    const bytes = view(address, length)
    let position = 0
    function integer(bits, maximum) {
      let value = 0
      for (let shift = 0; shift < bits && position < bytes.length; shift += 7) {
        const byte = bytes[position++]
        value += (byte & 127) * 2 ** shift
        if (byte < 128 && value <= maximum) return value
      }
      throw new RangeError('Invalid unsigned integer')
    }
    function number() { return integer(32, 0xffffffff) }
    function offset() { return integer(53, Number.MAX_SAFE_INTEGER) }
    function take(size) {
      const start = position
      position += size
      if (position > bytes.length) throw new RangeError('Truncated bytes')
      return bytes.subarray(start, position)
    }
    function data() { return take(number()) }
    function floating(size) {
      const part = take(size)
      const value = new DataView(part.buffer, part.byteOffset, size)
      const result = size === 4 ? value.getFloat32(0, true) : value.getFloat64(0, true)
      if (!Number.isFinite(result)) throw invalid
      return result
    }
    function flag() {
      const value = number()
      if (value > 1) throw new RangeError('Invalid boolean')
      return Boolean(value)
    }
    return { payload: payload === undefined ? undefined : view(payload, size), number, offset, flag, data, take, double: () => floating(8), single: () => floating(4), text: () => decodeText.decode(data()), done: () => position === bytes.length }
  }
  function unsigned(value) {
    const bytes = []
    while (value >= 128) {
      bytes.push(value % 128 + 128)
      value = Math.floor(value / 128)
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
    task.headers = undefined
    task.chunks = parts
    task.received = size
    return size
  }
