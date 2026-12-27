interface _BrowserOptions {
  readonly templates?: Readonly<Record<string, globalThis.HTMLTemplateElement>>
  readonly elements?: readonly string[]
  readonly modules?: Readonly<Record<string, string>>
  readonly parentPort?: globalThis.MessagePort
  readonly root?: globalThis.Element
  readonly onEvents?: () => void
  readonly storageNamespace?: string
  readonly signal?: globalThis.AbortSignal
}
