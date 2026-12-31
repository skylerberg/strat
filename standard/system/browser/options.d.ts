interface _BrowserOptions {
  readonly templates?: Readonly<Record<string, globalThis.HTMLTemplateElement>>
  readonly elements?: readonly string[]
  readonly frames?: Readonly<Record<string, globalThis.HTMLIFrameElement>>
  readonly windowOrigins?: readonly string[]
  readonly workers?: Readonly<Record<string, string>>
  readonly serviceWorkers?: Readonly<Record<string, string>>
  readonly audioWorklets?: Readonly<Record<string, string>>
  readonly parentPort?: globalThis.MessagePort
  readonly root?: globalThis.Element
  readonly onDomError?: (failure: {
    readonly phase: 'validation' | 'mutation'
    readonly reason: string
    readonly index?: number
    readonly command?: string
    readonly node?: number
    readonly listener?: number
  }) => void
  readonly onEvents?: () => void
  readonly storageNamespace?: string
  readonly signal?: globalThis.AbortSignal
}
