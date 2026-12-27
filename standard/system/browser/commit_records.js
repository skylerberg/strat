  host.web_async_idb_commit_records = transaction('readwrite', reader => {
    const edits = batch(reader, input => {
      const kind = input.number(), key = recordKey(input)
      if (kind > 3) throw invalid
      const value = kind < 2 || (kind === 3 && input.flag()) ? input.data().slice() : undefined
      return { kind, key, value }
    })
    return (store, receive) => {
      let index = 0
      function advance() {
        while (index < edits.length) {
          const { kind, key, value } = edits[index++]
          switch (kind) {
            case 0: store.put(value, key); break
            case 1: store.add(value, key); break
            case 2: store.delete(key); break
            case 3:
              receive(store.get(key), current => {
                if (value === undefined ? current !== undefined :
                  !(current instanceof Uint8Array) || value.length !== current.length ||
                  !value.every((byte, offset) => current[offset] === byte)) throw -14
                advance()
              })
              return
          }
        }
      }
      advance()
    }
  })
