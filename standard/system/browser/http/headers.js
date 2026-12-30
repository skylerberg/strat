  function headerFields(headers) {
    const entries = Array.from(headers)
    const parts = [unsigned(entries.length)]
    let count = parts[0].length
    for (const [name, value] of entries) {
      const pair = [...field(name), ...field(value)]
      for (const bytes of pair) count += bytes.length
      if (count > 65536) throw -2
      parts.push(...pair)
    }
    return parts
  }
