import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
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

const executable = build('arguments', '--release')
assert.equal(run(executable).length, 0)
assert.equal(run(executable, { args: ['app', '', 'café'] }).toString(), 'app\n\ncafé\n')
assert.equal(run(build('write', '--release')).toString(), 'hello\n')
assert.equal(run(build('lines', '--release'), { input: 'one\ntwo' }).toString(), 'one\ntwo\n')
assert.equal(run(build('unsupported')).toString(), 'resolve\nsocket\nprocess\n')
const streams = build('streams')
assert.equal(run(streams, { input: 'hello' }).toString(), 'hello')

function excessiveCount(memory) {
  return (descriptor, piece, count, transferred) => {
    memory().setUint32(transferred, memory().getUint32(piece + 4, true) + 1, true)
    return 0
  }
}

assert.throws(() => run(streams, { imports: memory => ({ fd_read: excessiveCount(memory) }) }), /exit status 1$/)
assert.throws(() => run(streams, { input: 'hello', imports: memory => ({ fd_write: excessiveCount(memory) }) }), /exit status 2$/)

const sleep = build('sleep', '--release')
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
  for (let index = 0; index < 20; index++) writeFileSync(join(workDir, 'x'.repeat(200) + index), '')
  let lookups = 0
  const fsOut = run(build('files', '--release'), {
    args: ['files', '/work'], preopens: { '/work': workDir },
    imports: (_, host) => {
      const get = host.fd_prestat_get
      return { fd_prestat_get(...args) { lookups++; return get(...args) } }
    },
  }).toString()
  assert.equal(lookups, 2)
  assert.equal(fsOut, 'hello wasi fs|13|1|0|hello WASI|hello WASI\n')
} finally {
  rmSync(workDir, { recursive: true })
}

let traceErr
try {
  run(build('backtrace'), { args: ['backtrace', 'panic'] })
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

function report(args, expectedStatus) {
  const result = spawnSync(process.argv[2], ['test', '--json', ...args], { encoding: 'utf8', timeout: 30000 })
  assert.equal(result.status, expectedStatus, result.stderr + result.stdout)
  return JSON.parse(result.stdout).tests
}

const testDir = mkdtempSync(join(tmpdir(), 'strat-wasi-test-cli-'))
const target = ['--target', 'wasm32-wasi']
try {
  const testFile = join(testDir, 'suite.strat')
  writeFileSync(testFile, `import standard.debug
import standard.console

capability fun read() -> Int64
type Fixed(value: Int64)
capability fun Fixed.read(self) -> Int64 implements read { self.value }

test group "fixed" {
  provide read from Fixed(value: 1) {
    test "provided" { assert read() == 1 }
  }
}
test group "setup" can panic {
  panic("setup failed")
  test "unreachable" { assert true }
}
test group "teardown" can panic {
  test "member" { assert true }
  panic("teardown failed")
}
test "passing echo" { debug.echo("hello") }
test "panic" can panic, console.print_error {
  console.print_error("ordinary")
  debug.echo("before")
  debug.echo("after")
  panic("boom")
}
`)
  const suite = ['--skip-proofs', ...target, testFile]
  const native = report(['--skip-proofs', '--match', 'passing echo', testFile], 0)
  assert.equal(native[0].cached, false)
  const tests = report(suite, 1)
  const named = name => tests.find(test => test.name === 'app.test "' + name + '"')
  assert.equal(named('provided').outcome, 'passed')
  assert.equal(named('unreachable').outcome, 'panicked')
  assert.match(named('unreachable').message, /^setup failed/)
  assert.match(named('member').message, /^teardown failed/)
  assert.equal(named('panic').outcome, 'panicked')
  assert.equal(named('panic').output, 'ordinary\n')
  assert.match(named('panic').echoed, /before\n.*after\n$/)
  assert.match(named('passing echo').echoed, /hello\n$/)
  assert.equal(named('passing echo').cached, false)
  const cached = report(suite, 1)
  assert.equal(cached.find(test => test.name === named('passing echo').name).cached, true)
  assert.equal(cached.find(test => test.name === named('panic').name).cached, false)

  const binary = join(testDir, 'suite.wasm')
  execFileSync(process.argv[2], ['test', ...target, '--skip-proofs', '-o', binary, testFile])
  const prebuilt = report([...target, '--run-binary', binary], 1)
  const outcomes = records => records.map(({ name, outcome }) => [name, outcome])
  assert.deepEqual(outcomes(prebuilt), outcomes(tests))
  const share = report([...target, '--run-binary', binary, '--share', '0/2'], 1)
  assert.deepEqual(outcomes(share), outcomes(prebuilt.filter((_, index) => index % 2 === 0)))

  writeFileSync(join(testDir, 'strat.toml'), '[package]\nname = "suite"\nstrat = "0.1"\n[test]\ntime_limit = 1\n')
  writeFileSync(testFile, `import standard.time
test "slow" can time.sleep { time.sleep(Duration.nanoseconds(3000000000)) }
test "fast" { assert true }
`)
  const limited = report([...target, '--skip-proofs', '-C', testDir], 1)
  assert.deepEqual(limited.map(test => test.outcome).sort(), ['passed', 'timed_out'])
} finally {
  rmSync(testDir, { recursive: true })
}
