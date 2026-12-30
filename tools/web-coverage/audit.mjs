import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import idl from '@webref/idl'
import events from '@webref/events'
import { inventory, review, surfaces } from './inventory.mjs'
import { decisions, families, glConstants } from './reviews.mjs'

const root = new URL('../../', import.meta.url)
const output = new URL('_build/web-coverage/', root)
const read = path => readFile(new URL(path, import.meta.url), 'utf8')
const files = await idl.listAll()
const sources = []
const specifications = {}
for (const [key, file] of Object.entries(files)) {
  const heading = (await file.text()).match(/^\/\/ Source: (.*) \((https?:\/\/.+)\)$/m)
  specifications[key] = { title: heading?.[1] ?? key, url: heading?.[2] }
  sources.push([key, await file.parse()])
}
const { owners, rows } = inventory(sources, await events.listAll())
const lineage = surfaces(owners)
const api = await read('../../standard/browser.strat')
const providers = await read('../../standard/system/browser.strat')
const capabilities = new Set(Array.from(api.matchAll(/^public capability fun (\w+)\(/gm), match => match[1]))
const implementations = new Set(Array.from(providers.matchAll(/^  implements browser\.(\w+)$/gm), match => match[1]))
for (const name of capabilities) {
  if (!implementations.has(name)) capabilities.delete(name)
}
review(rows, decisions.concat(glConstants(rows)), capabilities)
const counts = {}
for (const row of rows) counts[row.status] = (counts[row.status] ?? 0) + 1
const groups = {}
for (const [family, names] of Object.entries(families)) {
  const selected = names.split(' ')
  for (const name of selected) {
    if (!lineage.has(name)) throw new Error('Unknown interface ' + name)
  }
  const members = rows.filter(row => selected.includes(row.owner))
  groups[family] = Object.fromEntries(['bound', 'partial', 'missing', 'excluded', 'unreviewed'].map(status =>
    [status, members.filter(row => row.status === status).length]))
}
const versions = JSON.parse(await read('package.json')).dependencies
const definitions = owners.map(owner => ({ ...owner, lineage: [...lineage.get(owner.name)] }))
const data = { versions, specifications, owners: definitions, rows, families }
const html = await read('report.html')
await mkdir(output, { recursive: true })
await writeFile(new URL('inventory.json', output), JSON.stringify(data, null, 2) + '\n')
await writeFile(new URL('index.html', output), html.replace('INVENTORY_DATA', () => JSON.stringify(data).replaceAll('<', '\\u003c')))
console.log({ specifications: sources.length, definitions: owners.length, members: rows.length, ...counts })
console.table(groups)
console.log(fileURLToPath(new URL('index.html', output)))
for (const [name, counts] of Object.entries(groups)) {
  if (counts.unreviewed) throw new Error(name + ' has ' + counts.unreviewed + ' unreviewed members')
}
