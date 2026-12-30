  function inbox(maxBytes, { notify, detach, onEnd, onTake } = {}) {
    const entries = []
    let bytes = 0, waiter, terminal, pending = false
    function discard(size) {
      bytes -= size
      availableBytes += size
    }
    function take(task, poll, completion) {
      const entry = entries.shift()
      if (entry) {
        discard(entry.size)
        if (entry.tail) entry.parts.push(...entry.tail.chunks)
        onTake?.(entry.owner)
        return supply(task, poll ? [unsigned(1), ...entry.parts] : entry.parts)
      }
      if (!terminal) return supply(task, [unsigned(0)])
      const result = supply(task, completion?.() ?? terminal.result)
      onEnd?.()
      return result
    }
    function announce() {
      if (!entries.length && (!terminal || terminal.result === closed)) {
        pending = false
        return
      }
      if (active) {
        setTimeout(announce, 0)
        return
      }
      pending = false
      notify()
    }
    function wake() {
      if (waiter) waiter()
      else if (notify && !pending) {
        pending = true
        queueMicrotask(announce)
      }
    }
    function finish(result) {
      if (terminal) return
      terminal = { result }
      try { detach?.() }
      finally { if (!entries.length) wake() }
    }
    function stop(reason) {
      discard(bytes)
      entries.length = 0
      if (terminal) {
        if (reason === closed) terminal = { result: closed }
        return
      }
      finish(reason)
    }
    function push(parts, owner, continuous, target, pointer, append) {
      if (terminal) return
      const last = entries.at(-1)
      let previous
      if (continuous && last && last.owner === owner && last.target === target && last.pointer === pointer) {
        previous = last.tail
        discard(last.size)
        entries.pop()
      }
      const tail = append?.(previous)
      const size = parts.reduce((total, part) => total + part.length, tail?.size ?? 0)
      if (entries.length >= 256 || size > maxBytes - bytes || size > availableBytes) return stop(overflow)
      for (let index = 0; index < parts.length; index++) {
        const part = parts[index]
        if (part.byteLength !== part.buffer.byteLength || !(part.buffer instanceof ArrayBuffer)) {
          parts[index] = new Uint8Array(part)
        }
      }
      availableBytes -= size
      entries.push({ parts, size, owner, target, pointer, tail })
      bytes += size
      if (!last) wake()
    }
    function remove(source) {
      for (let index = entries.length - 1; index >= 0; index--) {
        if (entries[index].owner !== source && entries[index].target !== source) continue
        discard(entries[index].size)
        entries.splice(index, 1)
      }
    }
    function poll(task) {
      return waiter ? busy : take(task, true)
    }
    function wait(task, completion) {
      if (waiter) return Promise.resolve(busy)
      if (entries.length || terminal) return Promise.resolve(take(task, false, completion))
      return new Promise(resolve => {
        function settle(cancelled) {
          waiter = undefined
          task.cancel = undefined
          resolve(cancelled ? -3 : take(task, false, completion))
        }
        waiter = () => settle(false)
        task.cancel = () => settle(true)
      })
    }
    return { push, poll, wait, remove, stop, finish }
  }
