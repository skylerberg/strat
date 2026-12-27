  function inbox(maxBytes, notify) {
    const entries = []
    let bytes = 0, waiter, failure, terminal, pending = false
    function take() {
      if (failure) return failure
      const entry = entries.shift()
      if (!entry) return terminal
      bytes -= entry.size
      return entry.parts
    }
    function wake() {
      if (waiter) waiter(take())
      else if (notify && !pending) {
        pending = true
        queueMicrotask(() => {
          pending = false
          if (failure || entries.length) notify()
        })
      }
    }
    function stop(reason) {
      entries.length = bytes = 0
      failure = reason
      wake()
    }
    function push(parts, owner, continuous) {
      if (failure || terminal) return false
      const size = parts.reduce((total, part) => total + part.length, 0)
      const last = entries.at(-1)
      if (continuous && last && last.owner === owner) {
        bytes -= last.size
        entries.pop()
      }
      if (entries.length >= 256 || size > maxBytes - bytes) {
        stop(overflow)
        return false
      }
      entries.push({ parts, size, owner })
      bytes += size
      if (entries.length === 1) wake()
      return true
    }
    function remove(owner) {
      for (let index = entries.length - 1; index >= 0; index--) {
        if (entries[index].owner !== owner) continue
        bytes -= entries[index].size
        entries.splice(index, 1)
      }
    }
    function wait(task) {
      if (waiter) return Promise.resolve(busy)
      if (entries.length || failure || terminal) return Promise.resolve(supply(task, take()))
      return new Promise(resolve => {
        waiter = parts => {
          waiter = undefined
          task.cancel = undefined
          resolve(supply(task, parts))
        }
        task.cancel = () => waiter(-3)
      })
    }
    function finish(parts) {
      terminal = parts
      if (waiter) wake()
    }
    return { push, take, wait, remove, stop, finish }
  }
