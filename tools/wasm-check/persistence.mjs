export const persistence = `
public fun database_edits() -> Bool can browser.IndexedDB, panic {
  val database = browser.open_database("notes").expect("open database")
  val edits = [
    browser.RecordEdit.Insert(key: "a", value: [0, 255]),
    browser.RecordEdit.Expect(key: "a", value: Some([0, 255])),
    browser.RecordEdit.Put(key: "b", value: []),
  ]
  browser.commit_records(database, edits).expect("initial edits")
  if browser.read_records(database, ["a"], max_bytes: 1) != Err(browser.Error.TooLarge) { return false }
  if browser.record_keys(database, after: None, max_keys: 1) != Ok(["a"]) { return false }
  if browser.record_keys(database, after: Some("a"), max_keys: 2) != Ok(["b"]) { return false }
  val duplicate = [browser.RecordEdit.Remove("b"), browser.RecordEdit.Insert(key: "a", value: [2])]
  if !(browser.commit_records(database, duplicate) is Err(Conflict)) { return false }
  val stale = [browser.RecordEdit.Put(key: "a", value: [3]), browser.RecordEdit.Expect(key: "b", value: None)]
  if !(browser.commit_records(database, stale) is Err(Conflict)) { return false }
  if browser.read_records(database, ["a", "a"], max_bytes: 3) != Err(browser.Error.TooLarge) { return false }
  if browser.read_records(database, ["b", "missing"], max_bytes: 0) != Ok([Some([]), None]) { return false }
  val result = browser.read_records(database, ["b", "missing", "a"], max_bytes: 2)
  if result != Ok([Some([]), None, Some([0, 255])]) { return false }
  browser.close_database(database).is_ok() && browser.close_database(database).is_ok() &&
    browser.read_records(database, ["a"], max_bytes: 2) is Err(Closed)
}

public fun claim() -> Bool can browser.IndexedDB, panic {
  val result = browser.with_database("notes", fun(database) {
    val edits = [browser.RecordEdit.Expect(key: "owner", value: None), browser.RecordEdit.Put(key: "owner", value: [1])]
    browser.commit_records(database, edits)
  })
  match result {
    Ok(_) => true
    Err(Conflict) => false
    Err(_) => panic("unexpected edit failure")
  }
}

public fun quota_rollback() -> Bool can browser.IndexedDB, panic {
  val database = browser.open_database("notes").expect("open quota database")
  val edits = [browser.RecordEdit.Remove("b"), browser.RecordEdit.Put(key: "quota", value: [9])]
  val result = browser.commit_records(database, edits)
  val records = browser.read_records(database, ["b", "quota"], max_bytes: 2)
  browser.close_database(database).expect("close quota database")
  result is Err(QuotaExceeded) && records == Ok([Some([]), None])
}

public fun cancel_edit() -> Bool can browser.IndexedDB, tasks.Run, panic {
  val database = browser.open_database("notes").expect("open cancellation database")
  val cancelled = interrupt_edit(database)
  val records = browser.read_records(database, ["interrupted"], max_bytes: 1)
  browser.close_database(database).expect("close cancellation database")
  cancelled && records == Ok([None])
}

fun interrupt_edit(database: browser.Database) -> Bool can browser.commit_records, tasks.Run, panic {
  concurrent {
    {
      val edits = [browser.RecordEdit.Put(key: "interrupted", value: [1])]
      if !(browser.commit_records(database, edits) is Err(Cancelled)) { panic("expected cancelled transaction") }
    }
    return true
  }
  false
}

public fun save_private(bytes: List[UInt8]) -> UInt64
  can browser.Blobs, browser.begin_private_file, browser.read_into, browser.close_body, browser.write_from,
    browser.finish, browser.abort, run_forever, panic
{
  val blob = browser.blob_from_bytes(bytes, mime: "application/octet-stream").expect("create payload")
  val source = browser.open_blob(blob).expect("open payload")
  val destination = browser.begin_private_file("data.bin").expect("create private file")
  val count = browser.copy_to(source, destination).expect("copy to storage")
  browser.close_blob(blob).expect("close payload")
  count
}

public fun load_private() -> List[UInt8]
  can browser.open_private_file, browser.open_blob, browser.close_blob, browser.read_into, panic, run_forever
{
  val file = browser.open_private_file("data.bin").expect("open private file")
  val body = browser.open_blob(file).expect("stream private file")
  var bytes: List[UInt8] = []
  while browser.read_into(body, ref bytes, max_bytes: 65536).expect("read file") > 0 {}
  browser.close_blob(file).expect("release file")
  move bytes
}

public fun abort_private() -> Bool can browser.begin_private_file, browser.write_from, browser.abort, panic {
  val destination = browser.begin_private_file("data.bin").expect("replace file")
  browser.write_from(destination, [9]) == Ok(1) && browser.abort(destination).is_ok()
}

public fun delete_private() -> Bool can browser.PrivateFiles {
  browser.private_files(0) is Err(TooLarge) && browser.private_files(1) == Ok(["data.bin"]) &&
    browser.remove_private_file("data.bin").is_ok() && browser.open_private_file("data.bin") is Err(NotFound)
}

public fun storage_boundary() -> Bool can browser.open_database, browser.private_files {
  browser.open_database("notes") is Err(Unavailable) && browser.private_files(1) is Err(Unavailable)
}

public fun paths() -> Bool can browser.open_private_file, browser.begin_private_file, browser.remove_private_file {
  browser.open_private_file("../data.bin") is Err(Invalid) && browser.begin_private_file("..") is Err(Invalid) &&
    browser.remove_private_file("sub/data.bin") is Err(Invalid)
}

public fun estimate() -> Bool can browser.storage_estimate, browser.storage_persisted {
  browser.storage_estimate() is Ok(estimate) && estimate.quota is Some(quota) && quota > 0 &&
    browser.storage_persisted().is_ok()
}

public fun persistence_denied() -> Bool can browser.request_persistence {
  browser.request_persistence() == Ok(false)
}
`

export const persistenceExports = ['database_edits', 'claim', 'quota_rollback', 'cancel_edit', 'save_private',
  'load_private', 'abort_private', 'delete_private', 'storage_boundary', 'paths', 'estimate', 'persistence_denied']
