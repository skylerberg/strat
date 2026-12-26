import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { run } from './wasi.mjs'

function build(name, ...flags) {
  const directory = mkdtempSync(join(tmpdir(), 'strat-wasi-'))
  const output = join(directory, name + '.wasm')
  try {
    execFileSync(process.argv[2], [
      'build', '--skip-proofs', '--target', 'wasm32-wasi', ...flags,
      `integration-tests/codegen/wasi/${name}.strat`, '-o', output,
    ])
    return readFileSync(output)
  } finally {
    rmSync(directory, { recursive: true })
  }
}

const executable = build('arguments')
assert.equal(run(executable).length, 0)
assert.equal(run(executable, { args: ['app', '', 'café'] }).toString(), 'app\n\ncafé\n')
assert.equal(run(build('write')).toString(), 'hello\n')
assert.equal(run(build('lines'), { input: 'one\ntwo' }).toString(), 'one\ntwo\n')
assert.equal(run(build('unsupported', '--dev')).toString(), 'resolve\nsocket\nprocess\n')
const streams = build('streams', '--dev')
assert.equal(run(streams, { input: 'hello' }).toString(), 'hello')

function excessiveCount(memory) {
  return (descriptor, piece, count, transferred) => {
    memory().setUint32(transferred, memory().getUint32(piece + 4, true) + 1, true)
    return 0
  }
}

assert.throws(() => run(streams, { imports: memory => ({ fd_read: excessiveCount(memory) }) }), /exit status 1$/)
assert.throws(() => run(streams, { input: 'hello', imports: memory => ({ fd_write: excessiveCount(memory) }) }), /exit status 2$/)

const sleep = build('sleep')
const timeouts = []
let now = 0n
run(sleep, { imports: memory => ({
  clock_time_get(clock, precision, address) {
    memory().setBigUint64(address, now, true)
    return 0
  },
  poll_oneoff(subscription, event, count, received) {
    timeouts.push(memory().getBigUint64(subscription + 24, true))
    now += 100000n
    if (timeouts.length === 1) return 27
    memory().setUint32(received, 1, true)
    memory().setUint16(event + 8, timeouts.length === 2 ? 27 : 0, true)
    return 0
  },
}) })
assert.deepEqual(timeouts, [1000000n, 900000n, 800000n])

const workDir = mkdtempSync(join(tmpdir(), 'strat-wasi-fs-'))
try {
  const fsOut = run(build('files'), { args: ['files', '/work'], preopens: { '/work': workDir } }).toString()
  assert.equal(fsOut, 'hello wasi fs|13|1|0|hello WASI|hello WASI\n')
} finally {
  rmSync(workDir, { recursive: true })
}

let traceErr
try {
  run(build('backtrace', '--dev'), { args: ['backtrace', 'panic'] })
} catch (error) {
  traceErr = error
}
assert.ok(traceErr && /exit status 101$/.test(traceErr.message))
assert.match(traceErr.stderr, /panic: trace boom/)
assert.match(traceErr.stderr, /at .*backtrace\.strat:2:/)
assert.match(traceErr.stderr, /called at .*backtrace\.strat:7:/)
assert.match(traceErr.stderr, /called at .*backtrace\.strat:11:/)

const runOut = execFileSync(process.argv[2], [
  'run', '--skip-proofs', '--target', 'wasm32-wasi', 'integration-tests/codegen/wasi/arguments.strat', '--', 'one', 'two',
], { encoding: 'utf8' })
assert.ok(runOut.endsWith('one\ntwo\n'))

const testDir = mkdtempSync(join(tmpdir(), 'strat-wasi-test-cli-'))
try {
  const testFile = join(testDir, 'suite.strat')
  execFileSync('sh', ['-c', `cat > "${testFile}" <<'EOF'
test "passes on WASI" {
  assert 1 + 1 == 2
}
EOF`])
  const testOut = execFileSync(process.argv[2], ['test', '--skip-proofs', '--target', 'wasm32-wasi', testFile], { encoding: 'utf8' })
  assert.match(testOut, /1 passed/)
} finally {
  rmSync(testDir, { recursive: true })
}
