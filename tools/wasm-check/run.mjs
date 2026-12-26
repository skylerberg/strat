import { readFileSync } from 'node:fs'

const [hex, ...lines] = readFileSync(0, 'utf8').trim().split('\n')
const bytes = Buffer.from(hex, 'hex')
const { instance } = await WebAssembly.instantiate(bytes)

const pass = { i32: number => Number(BigInt.asIntN(32, number)), i64: number => BigInt.asIntN(64, number) }
const show = result => typeof result === 'bigint' ? BigInt.asUintN(64, result) : BigInt(result >>> 0)

let count = 0
let wrong = 0
for (const line of lines) {
  const [exported, type, name, ...cases] = line.split(' ')
  if (cases.length === 0) throw new Error(`${name} has no case`)
  for (const written of cases) {
    const [left, right, expected] = written.split(',').map(BigInt)
    let actual
    try { actual = show(instance.exports[exported](pass[type](left), pass[type](right))) } catch (error) { actual = error.message }
    count += 1
    if (actual !== expected) {
      wrong += 1
      if (wrong <= 40) console.log(`${name}(${left}, ${right}): expected ${expected}, got ${actual}`)
    }
  }
}
console.log(`${lines.length} operations, ${count} cases, ${wrong} wrong, ${bytes.length} bytes`)
process.exit(wrong === 0 && count > 0 ? 0 : 1)
