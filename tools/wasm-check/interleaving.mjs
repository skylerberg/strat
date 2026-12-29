function require(condition, message) {
  if (!condition) throw new Error(message)
}

function refuses(operation, pattern) {
  try { operation() } catch (error) {
    require(pattern.test(error.message), 'Unexpected refusal ' + error.message)
    return
  }
  throw new Error('Expected ' + pattern)
}

function gates() {
  const waiting = new Map()
  function pause(id, signal) {
    return new Promise((resolve, reject) => {
      waiting.set(id, { resolve, reject, signal })
    })
  }
  function take(id) {
    const event = waiting.get(id)
    require(event, 'Missing suspension ' + id)
    waiting.delete(id)
    return event
  }
  return { pause, take }
}

async function borrowChecks(instantiate, module) {
  const { pause, take } = gates()
  const api = await instantiate(module, { application: { pause } })
  const a = api.Box.new(1)
  const b = api.Box.new(2)
  const c = api.Box.new(3)
  const write = a.update(1)
  refuses(() => a.read(), /already borrowed/)
  refuses(() => a.update(9), /already borrowed/)
  refuses(() => a.consume(10), /already borrowed/)
  refuses(() => a.dispose(), /already borrowed/)
  refuses(() => api.transfer(c, b, a), /already borrowed/)
  require(c.read() === 3, 'Rejected move consumed its first argument')
  b.set(7)
  const other = b.update(2)
  c.dispose()
  take(2).resolve(13)
  await other
  require(b.read() === 13, 'Independent mutation')
  refuses(() => a.read(), /already borrowed/)
  take(1).resolve(14)
  await write
  const first = api.inspect(a, a, 3)
  const second = api.inspect(a, a, 4)
  refuses(() => a.set(0), /already borrowed/)
  take(4).resolve(0)
  require(await second, 'Second reader')
  refuses(() => a.dispose(), /already borrowed/)
  take(3).resolve(0)
  require(await first, 'First reader')
  a.set(22)
  const moving = a.consume(5)
  refuses(() => a.read(), /Disposed/)
  a.dispose()
  take(5).resolve(0)
  const moved = await moving
  require(moved.read() === 22, 'Consuming method did not return its value')
  moved.dispose()
  b.dispose()
}

async function transfers(instantiate, module) {
  const { pause, take } = gates()
  const app = await instantiate(module, { application: { pause } })
  const lines = []
  const log = console.log
  try {
    console.log = line => lines.push(line)
    const first = app.text('first', 1)
    const second = app.bytes(new Uint8Array([1, 2, 3]), 2)
    const third = app.text('third', 3)
    take(1).resolve(0)
    require(await first === 'first', 'First text')
    const fourth = app.text('fourth', 4)
    take(3).resolve(0)
    require(await third === 'third', 'Third text')
    take(2).resolve(0)
    require(String(await second) === '1,2,3', 'Bytes')
    take(4).resolve(0)
    require(await fourth === 'fourth', 'Fourth text')
    require(lines.join(',') === 'first,third,fourth', 'Interleaved partial console output')
  } finally {
    console.log = log
  }
}

async function failures(instantiate, module) {
  const { pause, take } = gates()
  const app = await instantiate(module, { application: { pause } })
  const first = app.bytes(new Uint8Array([7]), 1)
  const second = app.bytes(new Uint8Array([8]), 2)
  const one = take(1)
  const two = take(2)
  let cause
  try { app.crash() } catch (error) { cause = error }
  require(cause?.message.includes('broken'), 'Expected panic')
  require(one.signal.aborted && two.signal.aborted, 'Outstanding callbacks were not aborted')
  const results = await Promise.allSettled([first, second])
  require(results.every(result => result.status === 'rejected' && result.reason === cause), 'Failure fan-out')
  one.resolve(0)
  two.reject(new Error('late rejection'))
  await Promise.resolve()
  refuses(() => app.Box.new(0), /Failed Strat instance/)

  const another = await instantiate(module, { application: { pause } })
  const pending = another.bytes(new Uint8Array(), 3)
  const rejected = another.bytes(new Uint8Array(), 4)
  const error = new Error('failed callback')
  take(4).reject(error)
  const failures = await Promise.allSettled([pending, rejected])
  require(failures.every(outcome => outcome.reason === error), 'Callback failure fan-out')
  require(take(3).signal.aborted, 'Callback failure did not cancel its peer')
}

export async function checkInterleaving(instantiate, module) {
  await borrowChecks(instantiate, module)
  await transfers(instantiate, module)
  await failures(instantiate, module)
}
