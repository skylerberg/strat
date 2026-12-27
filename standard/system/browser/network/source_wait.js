  host.web_async_network_next_source = runtime.suspend(async (address, length) => {
    const queue = eventSources.get(input(address, length).number())
    return queue ? queue.wait(active) : closed
  }, -3)
