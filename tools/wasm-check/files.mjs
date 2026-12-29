export const files = `
public fun blob_lifetime() -> Bool can browser.Blobs, browser.ObjectUrls, browser.download_blob {
  val Ok(blob) = browser.blob_from_bytes([65, 66, 67], mime: "text/plain") else { return false }
  if blob.size() != 3 || !(browser.slice_blob(blob, start: 1, end: 4) is Err(Invalid)) { return false }
  val Ok(first) = browser.object_url(blob) else { return false }
  if browser.object_url(blob) != Ok(first) || !browser.revoke_url(blob).is_ok() { return false }
  val Ok(second) = browser.object_url(blob) else { return false }
  if first == second || !browser.download_blob(blob, filename: "letters.txt").is_ok() { return false }
  browser.close_blob(blob).is_ok() && browser.close_blob(blob).is_ok() && browser.object_url(blob) is Err(Closed)
}

public fun file_slice(ticket: UInt32) -> List[UInt8] can browser.open_file, browser.Blobs, browser.read_into {
  val Ok(blob) = browser.open_file(drop, transfer.Source.Drop(ticket), index: 0) else { return [] }
  val Ok(part) = browser.slice_blob(blob, start: 1, end: blob.size()) else { return [] }
  val _ = browser.close_blob(blob)
  val Ok(body) = browser.open_blob(part) else { return [] }
  var output: List[UInt8] = [0]
  if browser.read_into(body, ref output, max_bytes: 1) != Ok(1) { return [] }
  if browser.read_into(body, ref output, max_bytes: 1) != Ok(1) { return [] }
  val _ = browser.close_blob(part)
  if !(browser.read_into(body, ref output, max_bytes: 1) is Err(Closed)) { return [] }
  move output
}

public fun preview(ticket: UInt32) -> String can browser.open_file, browser.object_url, panic {
  val file = browser.open_file(drop, transfer.Source.Drop(ticket), index: 0).expect("selected file")
  browser.object_url(file).expect("preview URL")
}

public fun save() -> String can browser.Streaming, browser.Downloads, run_forever {
  val destination = match browser.begin_download("report.bin") {
    Ok(value) => value
    Err(Unsupported) => return "unsupported"
    Err(Cancelled) => return "cancelled"
    Err(_) => return "picker error"
  }
  val Ok(response) = browser.open_response(stream_request("/report"), limits()) else {
    val _ = browser.abort(destination)
    return "open error"
  }
  match browser.copy_to(response.body, destination) {
    Ok(count) => "\${count}"
    Err(QuotaExceeded) => "quota"
    Err(Denied) => "denied"
    Err(Network) => "network"
    Err(_) => "copy error"
  }
}

public fun cancel_save() -> Bool can browser.Downloads, tasks.Run, panic {
  val destination = browser.begin_download("report.bin").expect("destination")
  return cancel_write(destination) && browser.abort(destination).is_ok()
}

fun cancel_write(destination: browser.Destination) -> Bool can browser.write_from, tasks.Run, panic {
  concurrent {
    {
      if !(browser.write_from(destination, [42]) is Err(Cancelled)) { panic("expected cancellation") }
    }
    return true
  }
  false
}
`
