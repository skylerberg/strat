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
  let payload
  if (name === 'submit_packet') {
    names.splice(1, 1, 'packet.key', 'packet.timestamp_us', 'packet.duration_us')
    payload = 'packet.bytes'
  } else if (name === 'send_report') {
    names[1] = 'report.id'
    payload = 'report.bytes'
  } else if (!['seal', 'unseal'].includes(name)) {
    payload = parameters.match(/(\w+): List\[UInt8\]/)?.[1]
    if (payload) names.splice(names.indexOf(payload), 1)
  }
  const args = names.length === 1 ? names[0] : '(' + names.join(', ') + ')'
  const decode = result === 'Result[Unit, Error]' ? 'outcome' : 'decoded'
  let inputs = '', requirements = '', body = decode + '(' + service + '())'
  if (names.length) {
    inputs = 'input: intrinsic.Storage[UInt8], length: UInt64'
    requirements = '  requires length <= intrinsic.storage_length(input)\n'
    const bytes = payload ? 'metadata' : 'bytes'
    let storage = bytes + '.storage, intrinsic.storage_length(' + bytes + '.storage)'
    if (payload) {
      inputs += ', payload: intrinsic.Storage[UInt8], size: UInt64'
      requirements += '  requires size <= intrinsic.storage_length(payload)\n'
      storage = '\n        ' + storage + ', ' + payload + '.storage, intrinsic.storage_length(' + payload + '.storage),\n      '
    }
    body = `{
      let ${bytes} = binary.encode(${args})
      ${decode}(${service}(${storage}))
    }`
  }
  const signature = '(' + (parameters ? 'self, ' + parameters : 'self') + ') -> ' + result
  const qualified = signature.replace(/(?<!\.)\b[A-Z]\w*/g, type => types.has(type) ? 'browser.' + type : type)
  return `foreign nonblocking fn ${service}(${inputs}) -> Int32 from "strat_browser"
${requirements}  can system.foreign_io

capability fn SystemBrowser.${name}${qualified}
  implements browser.${name}
  can system.foreign_io
{
  match intrinsic.target() {
    LinuxX8664 | LinuxArm64 | Macos | Wasi => Err(browser.Error.Unsupported)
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
  for (const [, name] of manual.matchAll(/^foreign nonblocking fn (web_\w+)/gm)) {
    if (!imports.delete(name)) throw new Error('Missing service ' + name)
  }
  for (const service of imports) {
    const [, name] = /^web_(?:async_)?[a-z]+_(\w+)$/.exec(service)
    if (services.has(name)) throw new Error('Ambiguous service ' + name)
    services.set(name, service)
  }
  const methods = [manual + marker]
  for (const line of api.split('\n')) {
    if (!line.startsWith('public capability fn ')) continue
    const [, name, parameters, result] = /^public capability fn (\w+)\((.*)\) -> (Result\[.*\])$/.exec(line)
    if (manual.includes('  implements browser.' + name + '\n')) continue
    if (!services.has(name)) throw new Error('Missing provider for ' + name)
    methods.push(provider(name, parameters, result, services.get(name)))
    services.delete(name)
  }
  if (services.size) throw new Error('Unused services ' + [...services.values()].join(', '))
  generated(file, methods.join('\n\n') + '\n')
}
