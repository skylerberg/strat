import assert from 'node:assert/strict'
import test from 'node:test'
import { parse } from 'webidl2'
import { inventory, review, surfaces } from './inventory.mjs'

test('partial declarations preserve every overload and its source', () => {
  const { rows } = inventory([
    ['extra', parse('partial interface Surface { undefined draw(double x); };')],
    ['base', parse('interface Surface { undefined draw(); };')],
  ], [])
  assert.equal(rows.length, 1)
  assert.deepEqual(rows[0].declarations.map(item => item.source), ['extra', 'base'])
  assert.match(rows[0].declarations[0].signature, /draw\(double x\)/)
})

test('the surface of a derived interface includes mixins on its base once', () => {
  const { owners } = inventory([['a', parse(`
    interface mixin Paint { undefined paint(); };
    interface Base {};
    Base includes Paint;
    interface Canvas : Base {};
  `)]], [])
  assert.deepEqual([...surfaces(owners).get('Canvas')], ['Canvas', 'Base', 'Paint'])
})

test('an event is distinct from its handler attribute', () => {
  const { rows } = inventory([['a', parse('interface Peer { attribute EventHandler onclose; };')]],
    [{ type: 'close', interface: 'Event', targets: [{ target: 'Peer', bubbles: false }] }])
  review(rows, [{ owner: 'Peer', names: '@close', status: 'partial', binding: 'receive', note: 'Queue' }], new Set(['receive']))
  assert.deepEqual(rows.map(row => [row.name, row.status]), [['onclose', 'unreviewed'], ['close', 'partial']])
  assert.equal(rows[1].declarations[0].bubbles, false)
})

test('review keys cannot silently select both static and instance members', () => {
  const { rows } = inventory([['a', parse('interface Pair { static undefined run(); undefined run(); };')]], [])
  assert.equal(rows.length, 2)
  assert.throws(() => review(rows, [{ owner: 'Pair', names: 'run', status: 'missing', note: 'Absent' }], new Set()), /ambiguous/)
})

test('an obsolete public binding invalidates its review', () => {
  const decision = { owner: 'Port', names: 'send', status: 'bound', binding: 'send', note: 'Sends bytes' }
  assert.throws(() => review([], [decision], new Set()), /Unknown browser capability send/)
})

test('a removed IDL member invalidates its review', () => {
  const decision = { owner: 'Port', names: 'send', status: 'missing', note: 'Absent' }
  assert.throws(() => review([], [decision], new Set()), /Port.send/)
})

test('overlapping reviews are rejected', () => {
  const { rows } = inventory([['a', parse('interface Port { constructor(); };')]], [])
  const decision = { owner: 'Port', names: 'constructor', status: 'missing', note: 'Absent' }
  assert.throws(() => review(rows, [decision, decision], new Set()), /Repeated/)
})

test('an intentional exclusion must explain the decision', () => {
  const { rows } = inventory([['a', parse('interface Peer { undefined legacy(); };')]], [])
  const decision = { owner: 'Peer', names: 'legacy', status: 'excluded', note: 'Replaced by the asynchronous operation.' }
  review(rows, [decision], new Set())
  assert.equal(rows[0].status, 'excluded')
  assert.throws(() => review(rows, [{ ...decision, note: ' ' }], new Set()), /Invalid decision/)
})

test('the WebGL lookup decision applies only to constants accepted by the host', async () => {
  const { glConstants } = await import('./reviews.mjs')
  const { rows } = inventory([['a', parse(`
    interface WebGLRenderingContextBase {
      const unsigned long COLOR = 1;
      const unsigned long other = 2;
      attribute unsigned long CACHE;
    };
  `)]], [])
  review(rows, glConstants(rows), new Set(['gl_query']))
  assert.deepEqual(rows.map(row => row.status), ['partial', 'unreviewed', 'unreviewed'])
})
