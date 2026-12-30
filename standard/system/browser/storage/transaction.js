  const recordLimit = 16 * 1024 * 1024
  function recordKey(reader) {
    const bytes = reader.data()
    if (bytes.length > 1024) throw tooLarge
    return decodeText.decode(bytes)
  }
  function transaction(mode, decode, publish) {
    return suspendOperation((request, address, length) => {
      if (Number(length) > recordLimit) return tooLarge
      const reader = input(address, length)
      const entry = databases.get(reader.number())
      if (!entry?.database) return closed
      const execute = decode(reader)
      const tx = entry.database.transaction('records', mode)
      const store = tx.objectStore('records')
      return new Promise(resolve => {
        let failure, result = 0
        function abort(reason) {
          failure ??= reason
          try { tx.abort() } catch {}
        }
        function done(value) {
          entry.pending.delete(request.close)
          resolve(value)
        }
        entry.pending.add(request.close)
        request.cancelWith(() => abort(-3))
        tx.oncomplete = () => {
          if (request.stopped) return done(closed)
          try { done(publish ? publish(result) : result) }
          catch (error) { done(webError(error)) }
        }
        tx.onabort = () => done(failure ?? webError(tx.error))
        function step(action) {
          if (failure !== undefined) return
          try { action() } catch (error) { abort(webError(error)) }
        }
        function receive(operation, next) {
          operation.onsuccess = () => step(() => next(operation.result))
        }
        step(() => execute(store, receive, value => { result = value }))
      })
    })
  }
  function batch(reader, decode) {
    const count = reader.number()
    if (count > 1024) throw tooLarge
    return Array.from({ length: count }, () => decode(reader))
  }
