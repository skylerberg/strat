interface _BrowserOptions {
  readonly templates?: Readonly<Record<string, globalThis.HTMLTemplateElement>>
  readonly elements?: readonly string[]
  readonly workers?: Readonly<Record<string, string>>
  readonly serviceWorkers?: Readonly<Record<string, string>>
  readonly audioWorklets?: Readonly<Record<string, string>>
  readonly parentPort?: globalThis.MessagePort
  readonly root?: globalThis.Element
  readonly onEvents?: () => void
  readonly storageNamespace?: string
  readonly signal?: globalThis.AbortSignal
}
