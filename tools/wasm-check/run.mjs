import { readFileSync } from 'node:fs'
import { run } from './wasi.mjs'

const cell = new DataView(new ArrayBuffer(8))
const pass = {
  i32: number => Number(BigInt.asIntN(32, number)),
  i64: number => BigInt.asIntN(64, number),
  f32: bits => { cell.setUint32(0, Number(bits)); return cell.getFloat32(0) },
  f64: bits => { cell.setBigUint64(0, bits); return cell.getFloat64(0) },
}
const bitsOf = {
  f32: number => { cell.setFloat32(0, number); return BigInt(cell.getUint32(0)) },
  f64: number => { cell.setFloat64(0, number); return cell.getBigUint64(0) },
}
const showAs = type => type in bitsOf ? number => Number.isNaN(number) ? 'nan' : bitsOf[type](number) : show
const readAs = type => type in bitsOf ? bits => showAs(type)(pass[type](bits)) : String
const show = result => typeof result === 'bigint' ? BigInt.asUintN(64, result) : BigInt(result >>> 0)
const parse = written => written.split(',').map(BigInt)

let exports
let functions = 0
let count = 0
let wrong = 0
for (const line of readFileSync(0, 'utf8').trim().split('\n')) {
  const [exported, written, name, ...cases] = line.split(' ')
  if (exported === 'module') {
    exports = (await WebAssembly.instantiate(Buffer.from(written, 'hex'))).instance.exports
    continue
  }
  if (exported === 'run') {
    const output = run(Buffer.from(written, 'hex')).toString('hex')
    functions += 1
    count += 1
    if (output !== name) {
      wrong += 1
      console.log(`the program wrote ${output} instead of ${name}`)
    }
    continue
  }
  const [types, returned] = written.split(':').map(list => list.split(','))
  if (cases.length === 0) throw new Error(`${name} has no case`)
  functions += 1
  for (const [input, stated] of cases.map(one => one.split('='))) {
    const expected = stated.split(',').map((bits, position) => readAs(returned[position])(BigInt(bits))).join(',')
    let actual
    try {
      const results = exports[exported](...parse(input).map((number, position) => pass[types[position]](number)))
      actual = (Array.isArray(results) ? results : [results]).map((result, position) => showAs(returned[position])(result)).join(',')
    } catch (error) { actual = error.message }
    count += 1
    if (actual !== expected) {
      wrong += 1
      if (wrong <= 40) console.log(`${name}(${input}): expected ${expected}, got ${actual}`)
    }
  }
}
console.log(`${functions} functions, ${count} cases, ${wrong} wrong`)
process.exit(wrong === 0 && count > 0 ? 0 : 1)
