interface _BrowserOptions {
  readonly root?: globalThis.Element
  readonly onEvents?: () => void
  readonly storageNamespace?: string
  readonly signal?: globalThis.AbortSignal
}
