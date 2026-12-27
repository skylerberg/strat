  host.web_async_idb_record_keys = transaction('readonly', reader => {
    const range = reader.flag() ? IDBKeyRange.lowerBound(recordKey(reader), true) : null
    const count = reader.number()
    if (!count || count > 1024) throw invalid
    return (store, receive, complete) => {
      receive(store.getAllKeys(range, count), keys => complete([unsigned(keys.length), ...keys.flatMap(field)]))
    }
  })
