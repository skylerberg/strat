# Browser application plan

A Strat application should be able to use the browser without maintaining its own JavaScript bindings. The page grants access to resources and instantiates the module. The standard library owns host calls, event delivery, conversion, cancellation and teardown. Keep `strat_application` available for integrations with external libraries.

## Acceptance criteria

1. The [public module](../standard/browser.strat) declares a typed operation and its capability. A package grants exactly the operations its code needs. A non-browser provider reports `Unsupported`.
2. The generated loader includes only reachable services. A browser without an optional feature can still load the program. Every operation distinguishes unavailable APIs, denied permission, invalid input and closed resources where the platform permits it.
3. The host copies payloads before suspension, enforces size limits, and releases resources on cancellation, unmount or instance shutdown as appropriate. A handle cannot designate a resource in a different instance.
4. A real application consumes the result or event. A test checks an observable effect and at least one boundary condition. A mocked permission, device or transport verifies the adapter only. Physical interoperability is a separate result.
5. The [Webref ledger](../tools/web-coverage/reviews.mjs) records the reviewed declaration, limitations and public operation. The audit checks that the operation has a provider. An exclusion requires a rationale. A named event alone does not establish payload coverage.

## Application tests

Build the [workbench](../examples/browser-workbench/) and [task manager](../examples/browser-tasks/) with the checkout compiler. The [application runner](../tools/wasm-check/applications.mjs) builds both, serves them over loopback and exercises the following paths. Test pages contain only the module bootstrap. The runner supplies input and inspects the resulting UI.

| Workflow | Observable result | Additional coverage |
|---|---|---|
| First-person targeting | Capture the pointer, move a target relative to the reticle, score a hit, release | Coalesced deltas, button masks, controller changes and haptics |
| Drawing | Paint and clear a canvas | Pressure, tilt, twist, coalesced samples and prediction |
| Code editing | Read a UTF-8 file and save a draft with a physical shortcut | IME events, picker grants and restored file handles |
| Spreadsheet | Recompute a sum when either input changes | Multiple clipboard representations and format queries |
| Video meeting | Connect two local peers, render a camera frame, hang up | Sender encodings, transceiver negotiation and track replacement |
| Music | Play a scheduled chord and respond to a MIDI note | Media sources, spatial listener, automation, offline rendering and device cleanup |
| Offline editing | Save a note, reload and recover it | Transactions, worker file access, cache and service worker lifecycle |
| Mobile input | Tap the touch surface and report contacts and viewport scale | Touch lists, zoom, viewport movement and media query subscriptions |
| 3D model | Rotate a wireframe with a range input | GPU bundles, queries, external video textures and device errors |
| Task management | Add, edit, filter, check and delete items during a concurrent fetch | Form validation, history, window messaging and custom events |

These are small reference workflows. The camera test uses Chromium's synthetic video source. MIDI uses an injected keyboard. The browser reactor suite exercises browser adapters outside the UI. Run display, pointer, file and audio workflows on physical devices before claiming hardware compatibility.

## Running the checks

Use a compiler whose standard library points to this checkout. The commands assume Chrome is installed. Set `CHROME` to select another Chromium executable.

```sh
npm ci --prefix tools/web-coverage --ignore-scripts
npm test --prefix tools/web-coverage
npm run audit --prefix tools/web-coverage
npm install --prefix _build/browser-tools --ignore-scripts typescript@5.9.3 ws@8.23.4 playwright@1.66.1
export NODE_PATH="$PWD/_build/browser-tools/node_modules"
export PATH="$NODE_PATH/.bin:$PATH"
playwright install firefox webkit
node tools/wasm-check/browser.mjs _build/toolchain/bin/strat
node tools/wasm-check/applications.mjs _build/toolchain/bin/strat
```

## Coverage work remaining

The [audit](../tools/web-coverage/README.md) checks complete declarations for selected interfaces. It also records individual members of larger interfaces such as Window. The global inventory includes proposed APIs, enums, dictionaries, mixins and interfaces outside these groups. Keep a row unreviewed until the public type, provider and host behavior have all been inspected.

Work through the remaining inventory in dependency order. Each step adds the reviewed owners to the audit gate and a test that fails if the application loses the behavior.

1. **Events and document lifecycle.** Review EventTarget, Event, Window, Document and their mixins. Check focus order, shadow boundaries, event paths, trusted input, drag data and navigation. Exercise a cross-origin child with a grant and a denied source. Distinguish writable handler attributes from subscriptions.
2. **Editing and layout.** Review Node, Element, form controls, Selection, Range, InputEvent, composition and CSSOM. Test selection across composition, paste and undo, plus accessibility state and virtual keyboard changes. Extend observer options and record delivery where applications need the original node identities or values.
3. **Persistence and network.** Review URL, Request, Response, Streams, IndexedDB, Cache, service worker events, WebSocket and WebTransport. Check cancellation under backpressure, quota exhaustion, permission revocation, migration and offline restart. Use a live HTTP/3 endpoint to test transport interoperability independently of the host fixture.
4. **Rendering and media.** Review the remaining Canvas, WebGPU, media track, WebRTC, Web Audio and codec dictionaries and overloads. Test live camera switching and device loss. Exercise hardware decoding and adapters separately from software renderers.
5. **Devices, identity and internationalization.** Review the remaining Navigator interfaces, credentials, device protocols, sensors, notifications and permissions. Separate support for a permission descriptor from support for its operation. Test explicit denial, unplug, reconnection and revocation. Audit ECMA-402 separately from Webref.
6. **Snapshot maintenance.** Diff reference snapshots by owner, kind, scope, name and signature. Recheck overloads even when names stay fixed. Review every new declaration in a selected family before updating the snapshot. Track proposals and unavailable browser implementations separately from binding status.

A family is reviewed when every included row has a decision. It is usable for an application when the application's paths pass in every supported engine that implements the required APIs. Publish both results separately.
