import { commandTags, generated, providers } from './bindings.mjs'
import { createRequire } from 'node:module'
import { relative, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readdirSync } from 'node:fs'

const ts = createRequire(import.meta.url)('typescript')
const directory = new URL('../../standard/system/browser/', import.meta.url)
function serviceName(path) {
  return relative(fileURLToPath(directory), path).split(sep).join('/')
}
const files = readdirSync(directory, { recursive: true })
  .filter(name => name.endsWith('.js')).map(name => name.split(sep).join('/')).sort()
const program = ts.createProgram(files.map(name => fileURLToPath(new URL(name, directory))), { allowJs: true, noLib: true })
const checker = program.getTypeChecker()
const consumers = new Map(files.map(name => [name, new Set()]))
const imports = new Set()
for (const source of program.getSourceFiles()) {
  const file = serviceName(source.fileName)
  function visit(node) {
    if (ts.isElementAccessExpression(node) && node.expression.text === 'host') {
      throw new Error(file + ' indexes host. Use a named service assignment instead')
    }
    if (ts.isPropertyAccessExpression(node) && node.expression.text === 'host' && node.name.text.startsWith('web_')) {
      const name = node.name.text
      if (node.parent.left !== node || node.parent.operatorToken.kind !== ts.SyntaxKind.EqualsToken) {
        throw new Error(file + ' reads host.' + name + '. Call a shared function instead')
      }
      if (imports.has(name)) throw new Error('Duplicate service ' + name)
      imports.add(name)
      consumers.get(file).add(name)
    }
    if (ts.isIdentifier(node)) {
      const symbol = ts.isShorthandPropertyAssignment(node.parent)
        ? checker.getShorthandAssignmentValueSymbol(node.parent) : checker.getSymbolAtLocation(node)
      for (const declaration of symbol?.declarations ?? []) {
        if (!ts.isFunctionDeclaration(declaration) && !ts.isVariableDeclaration(declaration)) continue
        const dependency = serviceName(declaration.getSourceFile().fileName)
        if (dependency !== file) consumers.get(dependency).add(file)
      }
    }
    ts.forEachChild(node, visit)
  }
  visit(source)
}
const lines = commandTags(program.getSourceFiles())
const domCommands = lines.find(line => line.startsWith('enum browserCommand ')).split(' ').slice(2)
generated(new URL('dom/commands.js', directory), '  const domCommandNames = ' + JSON.stringify(domCommands) + '\n')
const visiting = new Set()
function emit(file) {
  if (!consumers.has(file)) return
  if (visiting.has(file)) throw new Error('Cycle at ' + file + ' through ' + [...visiting].join(' '))
  visiting.add(file)
  const names = [...consumers.get(file)].sort()
  for (const name of names) emit(name)
  visiting.delete(file)
  consumers.delete(file)
  lines.push([file, ...names].join(' '))
}
for (const file of files) emit(file)
providers(imports)
generated(new URL('services.txt', directory), lines.join('\n') + '\n')
