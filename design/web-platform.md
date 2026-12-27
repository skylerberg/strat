# Web platform coverage

The [public API](../standard/browser.strat) and its [host services](../standard/system/browser/) live in the standard library. The loader bundles retained services. Each row describes the supported subset. A missing host API returns `Unsupported` and an unavailable grant can return `Denied`.

| Area | Available | Remaining |
|---|---|---|
| DOM | Mounted trees, typed mutation batches, CSS, SVG, MathML, events, ARIA and element observers | Editing, hydration, templates, shadow roots, animation and fonts |
| Forms and lifecycle | Values, control properties, selection, keyboard and composition events | Validation, form data and page lifecycle |
| HTTP | Buffered and streaming Fetch, incremental SSE, WebSocket messages | Upload streams, reconnect policy, WebTransport |
| Storage | IndexedDB transactions, OPFS, Web Storage, Blobs, file inputs and downloads | Offline caches and service workers |
| Graphics | Canvas 2D, WebGL 1 and 2 drawing commands | OffscreenCanvas, ImageBitmap, WebGPU and more graphics operations |
| Media | Playback, camera and microphone capture | Web Audio, recording, screen sharing, WebRTC and codecs |
| Workers | Dedicated and shared workers, MessageChannel, BroadcastChannel, transferable buffers and Web Locks | Pools and worker deployment policy belong to the application |
| Identity and devices | Clipboard, fullscreen and media preferences | Passkeys, credentials, device access, permissions, OS integration, internationalization and performance tools |

## Workers and communication

Register trusted same-origin module URLs by name under `modules` in the factory options. The host controls the worker entry point and the capabilities supplied to its own instance. No callbacks, DOM root, namespace or Wasm memory are inherited. The [example bootstrap](../tools/wasm-check/worker-entry.mjs) loads a Strat module for both worker kinds.

Use `start_worker` with a registered module name, kind and worker name. On the worker side, call `parent_port` and post a ready message before the parent sends work. For shared workers pass the connecting MessagePort to the factory as `parentPort`. Closing a dedicated worker port terminates its worker. Closing a shared worker connection detaches just that port.

`channel` returns two connected ports. `broadcast` and `acquire_lock` require a nonempty `storageNamespace`. Release locks explicitly. Cancellation stops a pending lock request. Teardown releases outstanding locks and ports.

`post` copies the supplied bytes out of Wasm memory. `transfer_buffer` creates an independent, transferable ArrayBuffer. Successful `transfer` invalidates every copy of the sender handle. A failed transfer leaves the buffer available for retry or `release_buffer`. Broadcast ports only copy. Each instance admits 128 ports and 64 pending transfer buffers. Messages have a 1 MiB limit. Poll with `poll_message` or suspend with `next_message`. The inbox bounds queued messages by count and bytes. Use `close_port` after an overflow.
