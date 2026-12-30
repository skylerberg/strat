import { readFileSync, writeFileSync } from 'node:fs'

const standard = new URL('../../standard/', import.meta.url)
const api = readFileSync(new URL('browser.strat', standard), 'utf8')
const types = new Set([...api.matchAll(/^public (?:opaque )?type (\w+)/gm)].map(match => match[1]))

export function generated(file, source) {
  if (readFileSync(file, 'utf8') === source) return
  if (!process.argv.includes('--write')) throw new Error('Regenerate ' + file.pathname + ' with node tools/wasm-check/manifest.mjs --write')
  writeFileSync(file, source)
}

function provider(name, parameters, result, service) {
  const names = [...parameters.matchAll(/(\w+): /g)].map(match => match[1])
  const payloads = [...parameters.matchAll(/(\w+): List\[UInt8\](?=,|$)/g)]
  if (payloads.length > 1) throw new Error('Multiple payloads require a handwritten provider for ' + name)
  const payload = payloads[0]?.[1]
  if (payload) names.splice(names.indexOf(payload), 1)
  const decode = result === 'Result[Unit, Error]' ? 'outcome' : 'decoded'
  const encoded = payload ? 'metadata' : 'bytes'
  const buffers = []
  if (names.length) buffers.push(encoded)
  if (payload) buffers.push(payload)
  let inputs = buffers.length ? 'input: intrinsic.Storage[UInt8], length: UInt64' : ''
  let requirements = buffers.length ? '  requires length <= intrinsic.storage_length(input)\n' : ''
  const storage = buffers.map(buffer => `${buffer}.storage, intrinsic.storage_length(${buffer}.storage)`).join(', ')
  const bulk = buffers.length === 2
  if (bulk) {
    inputs += ', payload: intrinsic.Storage[UInt8], size: UInt64'
    requirements += '  requires size <= intrinsic.storage_length(payload)\n'
  }
  const call = `${decode}(${service}(${bulk ? '\n        ' + storage + ',\n      ' : storage}))`
  const args = names.length === 1 ? names[0] : '(' + names.join(', ') + ')'
  const body = names.length ? `{
      val ${encoded} = binary.encode(${args})
      ${call}
    }` : call
  const signature = '(' + (parameters ? 'self, ' + parameters : 'self') + ') -> ' + result
  const qualified = signature.replace(/(?<!\.)\b[A-Z]\w*/g, type => types.has(type) ? 'browser.' + type : type)
  return `foreign nonblocking fun ${service}(${inputs}) -> Int32 from "strat_browser"
${requirements}  can system.foreign_io

capability fun SystemBrowser.${name}${qualified}
  implements browser.${name}
  can system.foreign_io
{
  match intrinsic.target() {
    LinuxX8664 | LinuxArm64 | Macos | Wasi | WindowsX8664 => Err(browser.Error.Unsupported)
    Browser => ${body}
  }
}`
}

export function providers(imports) {
  const file = new URL('system/browser.strat', standard)
  const source = readFileSync(file, 'utf8')
  const marker = 'internal type SystemBrowser()'
  const prefix = source.split(marker)
  if (prefix.length !== 2) throw new Error('Expected one SystemBrowser declaration')
  const manual = prefix[0]
  const services = new Map()
  for (const [, name] of manual.matchAll(/^foreign nonblocking fun (web_\w+)/gm)) {
    if (!imports.delete(name)) throw new Error('Missing service ' + name)
  }
  for (const service of imports) {
    const [, name] = /^web_(?:async_)?[a-z]+_(\w+)$/.exec(service)
    if (services.has(name)) throw new Error('Ambiguous service ' + name)
    services.set(name, service)
  }
  const methods = [manual + marker]
  for (const line of api.split('\n')) {
    if (!line.startsWith('public capability fun ')) continue
    const [, name, parameters, result] = /^public capability fun (\w+)\((.*)\) -> (Result\[.*\])$/.exec(line)
    if (manual.includes('  implements browser.' + name + '\n')) continue
    if (!services.has(name)) throw new Error('Missing provider for ' + name)
    methods.push(provider(name, parameters, result, services.get(name)))
    services.delete(name)
  }
  if (services.size) throw new Error('Unused services ' + [...services.values()].join(', '))
  generated(file, methods.join('\n\n') + '\n')
}

export function commandTags(sources) {
  const used = new Map()
  for (const source of sources) {
    for (const [, type, variant] of source.text.matchAll(/\$\$(\w+)\.(\w+)\$\$/g)) {
      if (!used.has(type)) used.set(type, new Set())
      used.get(type).add(variant)
    }
  }
  const lines = []
  for (const name of [...used.keys()].sort()) {
    const variants = used.get(name)
    const [, module, type] = /^([a-z]+)([A-Z]\w*)$/.exec(name)
    const source = module === 'browser' ? api : readFileSync(new URL('browser/' + module + '.strat', standard), 'utf8')
    const declaration = source.split('public type ' + type + ' =')[1].split(/\n(?=[a-z])/)[0]
    const tags = [...declaration.matchAll(/(?:^|\|)\s*([A-Z]\w*)/g)].map(match => match[1])
    for (const tag of tags) {
      if (!variants.delete(tag)) throw new Error('Unhandled variant ' + name + '.' + tag)
    }
    if (variants.size) throw new Error('Unknown ' + name + ' variants ' + [...variants].join(', '))
    lines.push('enum ' + name + ' ' + tags.join(' '))
  }
  return lines
}
