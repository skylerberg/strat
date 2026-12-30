import { instantiate } from './board.mjs'

const api = await instantiate(await fetch('./board.wasm'), { storageNamespace: 'sync-file-worker' })
postMessage(await api.worker_file())
