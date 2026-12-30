  host.web_async_files_store_handle = transaction('readwrite', reader => {
    const key = recordKey(reader), handle = fileHandle(reader)
    return store => store.put(handle, [key])
  })
  host.web_async_files_load_handle = transaction('readonly', reader => {
    const key = recordKey(reader)
    return (store, receive, complete) => receive(store.get([key]), complete)
  }, value => value === undefined ? -15 : registerHandle(value))
  host.web_async_files_forget_handle = transaction('readwrite', reader => {
    const key = recordKey(reader)
    return store => store.delete([key])
  })
