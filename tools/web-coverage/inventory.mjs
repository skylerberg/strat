import { write } from 'webidl2'

export function inventory(sources, events) {
  const owners = new Map()
  const inclusions = []
  const members = new Map()
  function add(owner, kind, name, source, signature, modifiers = {}, metadata = {}) {
    const key = JSON.stringify([owner, kind, name, !!modifiers.static])
    if (!members.has(key)) members.set(key, { owner, kind, name, ...modifiers, declarations: [] })
    members.get(key).declarations.push({ source, signature, ...metadata })
  }
  for (const [source, definitions] of sources) {
    for (const definition of definitions) {
      if (definition.type === 'includes') {
        inclusions.push(definition)
        continue
      }
      const { name, type, inheritance, partial } = definition
      if (!partial) {
        if (owners.has(name)) throw new Error('Duplicate definition ' + name)
        const exposure = definition.extAttrs?.find(attribute => attribute.name === 'Exposed')
        owners.set(name, {
          name, type, source, inheritance, includes: [],
          exposure: exposure ? write([exposure]).trim().replace(/,$/, '') : '',
          signature: definition.members ? undefined : write([definition]).trim(),
        })
      }
      for (const member of definition.members ?? []) {
        const label = member.name || member.special || member.type
        add(name, member.type, label, source, write([member]).trim(), {
          static: member.special === 'static',
          readonly: member.readonly,
        })
      }
      for (const value of definition.values ?? []) add(name, 'enum value', value.value, source, JSON.stringify(value.value))
    }
  }
  for (const { target, includes } of inclusions) owners.get(target).includes.push(includes)
  for (const event of events) {
    for (const { target, bubbles } of event.targets) {
      add(target, 'event', event.type, event.href, event.interface, {}, { bubbles })
    }
  }
  const rows = [...members.values()]
  for (const row of rows) {
    if (!owners.has(row.owner)) throw new Error('Unknown declaration owner ' + row.owner)
  }
  return { owners: [...owners.values()], rows }
}

export function surfaces(owners) {
  const index = new Map(owners.map(owner => [owner.name, owner]))
  function lineage(name, seen) {
    if (seen.has(name)) return
    const owner = index.get(name)
    if (!owner) throw new Error('Unknown ancestor ' + name)
    seen.add(name)
    if (owner.inheritance) lineage(owner.inheritance, seen)
    for (const mixin of owner.includes) lineage(mixin, seen)
  }
  const result = new Map()
  for (const owner of owners) {
    const names = new Set()
    lineage(owner.name, names)
    result.set(owner.name, names)
  }
  return result
}

export function review(rows, decisions, capabilities) {
  const index = new Map()
  for (const row of rows) {
    const key = row.owner + (row.kind === 'event' ? '@' : '.') + row.name
    if (!index.has(key)) index.set(key, [])
    index.get(key).push(row)
    row.status = 'unreviewed'
  }
  for (const { owner, status, names, binding, note } of decisions) {
    if (!['missing', 'partial', 'bound', 'excluded'].includes(status) || !note?.trim()) throw new Error('Invalid decision for ' + owner)
    if (status !== 'missing' && status !== 'excluded' && !capabilities.has(binding)) throw new Error('Unknown browser capability ' + binding)
    for (const name of names.split(/\s+/)) {
      const key = owner + (name.startsWith('@') ? '' : '.') + name
      const matches = index.get(key)
      if (!matches || matches.length !== 1) throw new Error('Unknown or ambiguous review key ' + key)
      const [row] = matches
      if (row.status !== 'unreviewed') throw new Error('Repeated review key ' + key)
      Object.assign(row, { status, binding, note })
    }
  }
}
