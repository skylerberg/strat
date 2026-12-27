export const featureSource = `
use standard.browser
use standard.tasks

public fn transfer_bytes() -> Bool can browser.channel, browser.Messaging, browser.Transfers, panic {
  let pair = browser.channel().expect("channel")
  let buffer = browser.transfer_buffer([0, 255]).expect("buffer")
  browser.transfer(pair.first, buffer).expect("move")
  let moved = browser.transfer(pair.first, buffer) is Err(Closed)
  let bytes = browser.next_message(pair.second)
  let _ = browser.release_buffer(buffer)
  let _ = browser.close_port(pair.first)
  let _ = browser.close_port(pair.second)
  moved && bytes == Ok([0, 255])
}

public fn worker_entry() can browser.parent_port, browser.Messaging, panic {
  let port = browser.parent_port().expect("parent port")
  browser.post(port, [1]).expect("ready")
  let bytes = browser.next_message(port).expect("input")
  browser.post(port, bytes.map(fn(byte) { 255 - byte })).expect("output")
}

public fn worker_test(shared: Bool) -> Bool can browser.start_worker, browser.Messaging, panic {
  let kind = if shared { browser.WorkerKind.Shared } else { browser.WorkerKind.Dedicated }
  let worker = browser.start_worker("compute", kind, "test").expect("start worker")
  if browser.next_message(worker) != Ok([1]) { return false }
  browser.post(worker, [44]).expect("send")
  let result = browser.next_message(worker)
  browser.close_port(worker).expect("terminate")
  result == Ok([211]) && browser.poll_message(worker) is Err(Closed)
}

public fn channel_test() -> Bool can browser.broadcast, browser.Messaging, panic {
  let sender = browser.broadcast("status").expect("sender")
  let receiver = browser.broadcast("status").expect("receiver")
  browser.post(sender, [1, 2]).expect("send")
  let message = browser.next_message(receiver)
  let _ = browser.close_port(sender)
  let _ = browser.close_port(receiver)
  message == Ok([1, 2])
}

public fn locked() -> Bool can browser.acquire_lock, browser.release_lock, panic {
  let lock = browser.acquire_lock("edit", browser.LockMode.Exclusive).expect("acquire")
  browser.release_lock(lock).is_ok()
}
`
export const featureExports = ['transfer_bytes', 'worker_entry', 'worker_test', 'channel_test', 'locked']
