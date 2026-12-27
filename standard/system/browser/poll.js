  host.web_dom_try_next_event = () => mount ? mount.queue.poll(active) : closed
