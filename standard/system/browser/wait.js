  host.web_async_dom_next_event = runtime.suspend(async () => mount ? mount.queue.wait(active) : closed, -3)
