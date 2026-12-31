export const files = `
public fun text_clipboard_supported() -> Bool can browser.clipboard_supports {
  browser.clipboard_supports("text/plain") == Ok(true)
}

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

public fun choose_documents() -> Bool can browser.FileHandles, browser.seek_file, browser.truncate_file, browser.Downloads, browser.IndexedDB, browser.StoredHandles, panic {
  val root = browser.pick_directory(browser.default_location, browser.FileAccess.ReadWrite).expect("pick directory")
  val entry = browser.EntryName(kind: browser.FileKind.File, name: "example.txt")
  val child = browser.child_handle(root.handle, entry, create: true).expect("create file")
  val destination = browser.begin_file_write(child.handle, keep_existing_data: false).expect("start replacement")
  val _ = browser.write_from(destination, [1, 2, 3]).expect("write replacement")
  browser.seek_file(destination, 1).expect("seek")
  val _ = browser.write_from(destination, [9]).expect("replace byte")
  browser.truncate_file(destination, 2).expect("truncate")
  browser.finish(destination).expect("commit replacement")
  val database = browser.open_database("handles").expect("open handles")
  browser.store_handle(database, key: "workspace", handle: root.handle).expect("persist directory")
  browser.commit_records(database, [browser.RecordEdit.Put(key: "workspace", value: [42])]).expect("write record")
  val listed = browser.record_keys(database, after: None, max_keys: 8) == Ok(["workspace"])
  browser.close_database(database).expect("close handles")
  browser.release_handle(child.handle).expect("release file")
  browser.release_handle(root.handle).expect("release directory")
  listed && browser.file_blob(child.handle) is Err(Closed)
}

public fun reopen_documents() -> Bool can browser.FileHandles, browser.StoredHandles, browser.IndexedDB, browser.close_blob, panic {
  val database = browser.open_database("handles").expect("reopen handles")
  val root = browser.load_handle(database, key: "workspace").expect("restore directory")
  browser.forget_handle(database, key: "workspace").expect("forget directory")
  if !(browser.load_handle(database, key: "workspace") is Err(NotFound)) { return false }
  browser.close_database(database).expect("close handles")
  val entry = browser.EntryName(kind: browser.FileKind.File, name: "example.txt")
  if browser.directory_entries(root.handle, limit: 1) != Ok([entry]) { return false }
  if !(browser.directory_entries(root.handle, limit: 0) is Err(TooLarge)) { return false }
  val child = browser.child_handle(root.handle, entry, create: false).expect("get file")
  val filter = browser.FileFilter(description: "Text", extensions: ["text/plain": [".txt"]])
  val location = browser.PickerLocation(id: Some("editor"), start: Some(browser.PickerStart.Handle(root.handle)))
  val picker = browser.FilePicker(location: move location, types: [move filter], exclude_all: true)
  val files = browser.pick_files(picker, multiple: true).expect("select files")
  val Some(file) = files.first() else { return false }
  if browser.same_entry(file.handle, child.handle) != Ok(true) { return false }
  if browser.resolve_entry(root.handle, file.handle) != Ok(Some(["example.txt"])) { return false }
  val blob = browser.file_blob(file.handle).expect("open selected file")
  browser.close_blob(blob).expect("close selected file")
  if !(browser.remove_entry(root.handle, name: "../example.txt", recursive: false) is Err(Invalid)) { return false }
  browser.remove_entry(root.handle, name: "example.txt", recursive: false).expect("remove child")
  browser.release_handle(child.handle).expect("release child")
  browser.release_handle(root.handle).expect("release directory")
  browser.release_handle(file.handle).expect("release file")
  blob.size() == 2
}

public fun save_picker() -> Bool can browser.pick_save_file, browser.release_handle, panic {
  val document = browser.pick_save_file(browser.all_files, Some("draft.txt")).expect("choose save location")
  browser.release_handle(document.handle).expect("release chosen file")
  document.entry.name == "draft.txt" && document.entry.kind is File
}

public fun access_modes() -> Bool can browser.FileHandles, panic {
  val entry = browser.pick_directory(browser.default_location, browser.FileAccess.Read).expect("pick directory")
  if !(browser.child_handle(entry.handle, browser.EntryName(kind: browser.FileKind.File, name: "new"), create: true) is Err(Denied)) {
    return false
  }
  val read = browser.file_permission(entry.handle, browser.FileAccess.Read)
  val write = browser.request_file_permission(entry.handle, browser.FileAccess.ReadWrite)
  browser.release_handle(entry.handle).expect("release directory")
  read is Ok(Prompt) && write is Ok(Denied)
}

public fun worker_file() -> Bool can browser.SyncFiles, browser.remove_private_file, panic {
  val file = browser.open_sync_file("notes", create: true).expect("open worker file")
  browser.truncate_sync_file(file, 0).expect("empty file")
  if browser.write_sync_file(file, None, [1, 2, 3]) != Ok(3) { return false }
  if browser.write_sync_file(file, Some(1), [8]) != Ok(1) { return false }
  browser.flush_sync_file(file).expect("flush file")
  val length = browser.sync_file_size(file)
  val contents = browser.read_sync_file(file, Some(0), limit: 4)
  browser.close_sync_file(file).expect("close file")
  browser.remove_private_file("notes").expect("delete file")
  length == Ok(3) && contents == Ok([1, 8, 3]) && browser.sync_file_size(file) is Err(Closed)
}

public fun cancelled_picker() -> Bool can browser.pick_files {
  browser.pick_files(browser.all_files, multiple: false) is Err(Cancelled)
}

public fun clipboard_formats() -> Bool can browser.Clipboard {
  val text = transfer.Representation(mime: "text/plain", bytes: [65])
  val custom = transfer.Representation(mime: "web application/x-example", bytes: [0, 255])
  val item = transfer.Item(presentation: transfer.Presentation.Unspecified, representations: [copy(text), move custom])
  val duplicate = transfer.Item(presentation: transfer.Presentation.Unspecified, representations: [copy(text), copy(text)])
  browser.write_clipboard_items([move duplicate]) is Err(Invalid) &&
    browser.write_clipboard_items([copy(item)]).is_ok() && browser.read_clipboard_items([], limit: 2) is Err(TooLarge) &&
    browser.read_clipboard_items([], limit: 3) == Ok([move item]) && browser.clipboard_supports("text/plain") == Ok(true)
}
`

export const fileExports = ['save_picker', 'worker_file', 'choose_documents', 'reopen_documents', 'access_modes', 'cancelled_picker', 'clipboard_formats']
