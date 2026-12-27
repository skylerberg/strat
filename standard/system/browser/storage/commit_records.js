  host.web_async_idb_commit_records = transaction('readwrite', reader => {
    const edits = batch(reader, input => {
      const kind = input.number(), key = recordKey(input)
      switch (kind) {
        case $$browserRecordEdit.Put$$:
        case $$browserRecordEdit.Insert$$: return { kind, key, value: input.data().slice() }
        case $$browserRecordEdit.Remove$$: return { kind, key }
        case $$browserRecordEdit.Expect$$: return { kind, key, value: input.flag() ? input.data().slice() : undefined }
        default: throw invalid
      }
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
