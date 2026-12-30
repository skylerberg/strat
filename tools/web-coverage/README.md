# Audit the browser library

Run these commands from the repository root with Node.js and npm.

```sh
npm ci --prefix tools/web-coverage --ignore-scripts
npm test --prefix tools/web-coverage
npm run audit --prefix tools/web-coverage
```

Open `_build/web-coverage/index.html` locally. The report embeds its data
and works offline. Select **All members** to search the full inventory.
Use the definition picker to inspect one type and its ancestors and
mixins. Expand a member to see each source declaration. A type with no
members still appears in the picker. The JSON representation lives at
`_build/web-coverage/inventory.json`. Both files are generated locally.
This tool adds no dependency to the compiler, generated modules or application bundles.

## Counting rules

The lockfile pins the [W3C Webref](https://github.com/w3c/webref) IDL
and event extracts and the [Web IDL parser](https://github.com/w3c/webidl2.js).
A snapshot includes proposals and features with limited implementation.
It does not describe the availability of an API in a specific browser.
CSS properties, HTML elements, ECMA-402 internationalization, extension
APIs and platform semantics outside the extracts need separate audits.

Each row groups declarations by owner, kind, static or instance scope and
name. Partial definitions extend the original owner. An overloaded
method counts once. All its signatures remain in the report. The
definition picker includes inherited instance members and included
mixins, while totals count declarations only at their original owner.
The report records events by target and event name. A handler attribute
such as `onmessage` and a `message` event have distinct rows.

The initial manual review covers constructors, operations, attributes
and events declared on the specific owners in [reviews.mjs](reviews.mjs).
Fields, constants, enum values and collection declarations also appear
in the inventory. Use the definition picker for typedefs and callbacks.

## Reviewing a binding

Follow the public Strat operation through its provider and host service.
Compare the reachable input types, overloads, return values, lifetime,
errors and events with the source declarations. A JavaScript call used
only to implement another operation does not establish a public binding.

| Status | Evidence |
|---|---|
| Excluded | A documented language or platform decision rules out this binding. |
| Unreviewed | No decision recorded. The API may already be supported. |
| Missing | No independently usable operation or event delivery was found. |
| Partial | A named capability exposes some behavior with a documented restriction. |
| Bound | A named capability directly exposes the reviewed operation. This alone does not establish behavioral conformance. |

Add a decision in [reviews.mjs](reviews.mjs). Use `@name` for an event.
List the public capability for partial and bound decisions. State the
observable difference for a partial binding. Split a group if members
have different restrictions. The audit rejects duplicate, ambiguous and
unknown names and checks mapped capability and provider declarations.
It cannot verify that a provider behaves as specified. A binding change
also needs a focused behavioral test in the owning library or browser
harness.

For a snapshot update, save the previous JSON, update the exact package
versions and lockfile, and regenerate. Compare declarations by owner,
kind, scope and name. Review changed signatures and event targets even
when the name is unchanged. New names start unreviewed. Update the
[coverage guide](../../design/web-platform.md) when counts or priorities
change. Keep the generated extracts out of version control.

## Review gate

The CI audit fails if any declaration of a selected owner lacks a decision.
The family totals count every owned row, including constants and iterables.
Reviewing one method on a large interface does not add that interface to the
gate. The report includes individual decisions outside the selected families.
The [application plan](../../design/browser-applications.md) lists the remaining
review and the observable checks for each workflow.
