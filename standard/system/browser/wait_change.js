  host.web_async_navigation_next_change = runtime.suspend(async () =>
    globalThis.history ? navigationChanges().wait(active) : unsupported, -3)
