export function checkBlobUrls(app, check) {
  const click = HTMLAnchorElement.prototype.click
  const revoke = URL.revokeObjectURL
  const revoked = []
  let download
  try {
    HTMLAnchorElement.prototype.click = function () { download = this }
    URL.revokeObjectURL = url => {
      revoked.push(url)
      revoke.call(URL, url)
    }
    check(app.blob_lifetime(), 'Blob aliases and slice bounds')
    check(download.download === 'letters.txt' && download.href.startsWith('blob:'), 'download link')
    check(revoked.length === 2 && revoked[1] === download.href, 'object URL revocation')
  } finally {
    HTMLAnchorElement.prototype.click = click
    URL.revokeObjectURL = revoke
  }
}

export async function checkDownloads(api, check) {
  const original = globalThis.fetch
  const picker = Object.getOwnPropertyDescriptor(globalThis, 'showSaveFilePicker')
  function install(value) {
    Object.defineProperty(globalThis, 'showSaveFilePicker', { configurable: true, value })
  }
  try {
    install(undefined)
    check(await api.save() === 'unsupported', 'missing save picker')
    install(async () => { throw new DOMException('dismissed', 'AbortError') })
    check(await api.save() === 'cancelled', 'save picker cancellation')

    let pulls = 0, aborts = 0, commits = 0, cancels = 0
    let wrote, resume
    const firstWrite = new Promise(resolve => { wrote = resolve })
    const output = []
    const sink = {
      async write(bytes) {
        output.push(...bytes)
        if (output.length === 2) await new Promise(resolve => { resume = resolve; wrote() })
      },
      async close() { commits++ },
      async abort() { aborts++ },
    }
    install(async ({ suggestedName }) => {
      check(suggestedName === 'report.bin', 'suggested filename')
      return { createWritable: async () => sink }
    })
    globalThis.fetch = async () => new Response(new ReadableStream({
      pull(controller) {
        if (pulls === 0) controller.enqueue(Uint8Array.of(1, 2))
        else if (pulls === 1) controller.enqueue(Uint8Array.of(3))
        else controller.close()
        pulls++
      },
    }, { highWaterMark: 0 }))
    const saving = api.save()
    await firstWrite
    check(pulls === 1 && !commits, 'no reads during a pending write')
    resume()
    check(await saving === '3' && String(output) === '1,2,3', 'streamed download')
    check(commits === 1 && aborts === 0, 'commit at EOF')

    globalThis.fetch = async () => new Response(new ReadableStream({
      start(controller) { controller.enqueue(Uint8Array.of(42)) },
      cancel() { cancels++ },
    }))
    sink.write = async () => { throw new DOMException('full', 'QuotaExceededError') }
    check(await api.save() === 'quota' && aborts === 1 && cancels === 1, 'write error cancels source')

    globalThis.fetch = async () => new Response(new ReadableStream({
      pull(controller) { controller.error(new TypeError('read failed')) },
    }))
    check(await api.save() === 'network' && aborts === 2, 'read error abandons output')

    globalThis.fetch = async () => new Response(null)
    sink.close = async () => { throw new DOMException('permission lost', 'NotAllowedError') }
    check(await api.save() === 'denied' && aborts === 3, 'commit failure')
    sink.write = () => new Promise(resolve => { resume = resolve })
    check(await api.cancel_save() && aborts === 4, 'cancel a pending write')
    resume()
  } finally {
    globalThis.fetch = original
    if (picker) Object.defineProperty(globalThis, 'showSaveFilePicker', picker)
    else delete globalThis.showSaveFilePicker
  }
}
