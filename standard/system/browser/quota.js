  function storageManager(method, encode) {
    return suspendOperation(async () => {
      const manager = globalThis.navigator?.storage
      if (!manager?.[method]) return unsupported
      return encode(await manager[method]())
    })
  }
  function estimatedBytes(value) {
    return Number.isSafeInteger(value) && value >= 0 ? [unsigned(1), unsigned(value)] : [unsigned(0)]
  }
  host.web_async_quota_storage_estimate = storageManager('estimate', estimate =>
    [...estimatedBytes(estimate.usage), ...estimatedBytes(estimate.quota)])
  host.web_async_quota_storage_persisted = storageManager('persisted', value => [unsigned(+value)])
  host.web_async_quota_request_persistence = storageManager('persist', value => [unsigned(+value)])
