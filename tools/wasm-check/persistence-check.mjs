export async function checkPersistence(api, instantiate, source, check) {
  check(await api.estimate(), 'storage estimate and persistence status')
  const originalPersist = StorageManager.prototype.persist
  try {
    StorageManager.prototype.persist = async () => false
    check(await api.persistence_denied(), 'persistence declined')
  } finally {
    StorageManager.prototype.persist = originalPersist
  }
  check(await api.database_edits(), 'ordered edits and transaction rollback')
  const put = IDBObjectStore.prototype.put
  try {
    IDBObjectStore.prototype.put = function (value, key) {
      if (key === 'quota') throw new DOMException('full', 'QuotaExceededError')
      return put.call(this, value, key)
    }
    check(await api.quota_rollback(), 'quota failure rolls back earlier requests')
  } finally {
    IDBObjectStore.prototype.put = put
  }
  check(await api.cancel_edit(), 'cancelled transaction rolls back')
  const other = await instantiate(source, { storageNamespace: 'records' })
  const claims = await Promise.all([api.claim(), other.claim()])
  check(claims[0] !== claims[1], 'one conditional update wins across connections')
  check(await api.paths(), 'private file names stay inside the namespace')
  const bytes = new Uint8Array(65537)
  bytes[0] = 1
  bytes[65535] = 254
  bytes[65536] = 255
  check(await api.save_private(bytes) === BigInt(bytes.length), 'private file crosses the transfer boundary')
  check(await api.abort_private(), 'abandon private file replacement')
  const stored = await other.load_private()
  check(stored.length === bytes.length && stored.every((byte, index) => byte === bytes[index]), 'aborted replacement preserves data')
  const separate = await instantiate(source, { storageNamespace: 'records-2' })
  check(await separate.claim(), 'independent database namespaces')
  check(await separate.save_private(Uint8Array.of(7)) === 1n && await separate.delete_private(), 'independent private files')
  check(await api.delete_private(), 'private file listing and deletion')
  const disabled = await instantiate(source)
  check(await disabled.storage_boundary(), 'storage requires a namespace')
}
