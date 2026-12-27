  host.web_async_idb_read_records = transaction('readonly', reader => {
    const keys = batch(reader, recordKey)
    const limit = Math.min(reader.number(), recordLimit)
    return (store, receive, complete) => {
      const parts = [unsigned(keys.length)]
      let index = 0, size = 0
      function read() {
        if (index === keys.length) return complete(parts)
        receive(store.get(keys[index++]), value => {
          if (value === undefined) parts.push(unsigned(0))
          else {
            if (!(value instanceof Uint8Array)) throw invalid
            size += value.length
            if (size > limit) throw tooLarge
            parts.push(unsigned(1), ...field(value))
          }
          read()
        })
      }
      read()
    }
  })
