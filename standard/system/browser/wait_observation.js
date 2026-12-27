  host.web_async_dom_observation_wait = runtime.suspend(async id => {
    const entry = observations.get(id >>> 0)
    return entry ? entry.queue.wait(active) : closed
  }, -3)
