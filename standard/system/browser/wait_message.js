  host.web_async_workers_next_message = runtime.suspend(async (address, length) => {
    const entry = ports.get(input(address, length).number())
    return entry ? entry.queue.wait(active) : closed
  }, -3)
