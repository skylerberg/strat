  host.web_async_idb_commit_records = transaction('readwrite', reader => {
    const edits = batch(reader, input => {
      const kind = input.number(), key = recordKey(input)
      if (kind > $$browserRecordEdit.Expect$$) throw invalid
      const value = kind < $$browserRecordEdit.Remove$$ || (kind === $$browserRecordEdit.Expect$$ && input.flag()) ? input.data().slice() : undefined
      return { kind, key, value }
    })
    return (store, receive) => {
      let index = 0
      function advance() {
        while (index < edits.length) {
          const { kind, key, value } = edits[index++]
          switch (kind) {
            case $$browserRecordEdit.Put$$: store.put(value, key); break
            case $$browserRecordEdit.Insert$$: store.add(value, key); break
            case $$browserRecordEdit.Remove$$: store.delete(key); break
            case $$browserRecordEdit.Expect$$:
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
