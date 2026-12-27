export async function checkStreams(api, check) {
  const original = globalThis.fetch
  try {
    let pending
    globalThis.fetch = (_, { signal }) => new Promise((resolve, reject) => {
      pending = signal
      signal.addEventListener('abort', () => reject(signal.reason), { once: true })
    })
    check(await api.cancel_open() && pending.aborted, 'cancel before headers')
    let cancelled = 0
    globalThis.fetch = async () => new Response(new ReadableStream({ cancel() { cancelled++ } }))
    check(await api.scoped_error() && cancelled === 1, 'scoped cleanup on error')
    const stalled = await api.download_stream('/pending', 3n, 5000)
    check(await stalled.cancel() && cancelled === 2 && await stalled.read(1) === 'closed', 'cancel read')
    stalled.dispose()
    let pulls = 0
    const slab = new Uint8Array(1024)
    slab.set([97, 98, 99])
    globalThis.fetch = async () => new Response(new ReadableStream({
      pull(controller) {
        if (pulls++ === 0) controller.enqueue(slab.subarray(0, 3))
        else controller.close()
      },
    }, { highWaterMark: 0 }))
    const partial = await api.download_stream('/partial', 3n, 5000)
    check(!pulls && await partial.read(2) === 'Aab', 'read on demand')
    slab.fill(0)
    check(await partial.read(2) === 'Ac' && pulls === 1, 'compact suffix before another pull')
    check(await partial.read(2) === 'A' && pulls === 2, 'EOF after suffix')
    partial.dispose()
    globalThis.fetch = async () => new Response(new ReadableStream({
      start(controller) {
        controller.enqueue(Uint8Array.of(97))
        controller.enqueue(Uint8Array.of(98))
        controller.close()
      },
    }))
    const limited = await api.download_stream('/partial', 1n, 5000)
    check(await limited.read(1) === 'Aa' && await limited.read(1) === 'limit', 'cumulative byte limit')
    limited.dispose()
  } finally {
    globalThis.fetch = original
  }
  const stream = await api.download_stream('/letters', 6n, 5000)
  check(await stream.read(0) === 'invalid', 'positive read bound')
  let text = ''
  for (;;) {
    const part = await stream.read(2)
    check(part.startsWith('A') && part.length <= 3, 'append to prefix')
    if (part === 'A') break
    text += part.slice(1)
  }
  check(text === 'abcdef' && await stream.read(1) === 'closed', 'exact limit and EOF')
  check(await stream.close() && await stream.close(), 'idempotent close')
  stream.dispose()
  const stalled = await api.download_stream('/stall', 100n, 5000)
  const waiting = stalled.read(32)
  check(await stalled.read(1) === 'busy', 'single reader')
  check(await stalled.close() && await waiting === 'closed', 'close during read')
  check(await stalled.close() && await stalled.read(1) === 'closed', 'stale body')
  stalled.dispose()
  const idle = await api.download_stream('/stall', 100n, 10)
  check(await idle.read(1) === 'timeout', 'idle read deadline')
  idle.dispose()
}
