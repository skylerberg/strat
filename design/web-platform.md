# Web platform coverage

The [public API](../standard/browser.strat) and its [host services](../standard/system/browser/) live in the standard library. The loader bundles retained services. Each row describes the supported subset. A missing host API returns `Unsupported` and an unavailable grant can return `Denied`.

| Area | Available | Remaining |
|---|---|---|
| DOM | Mounted trees, pointer lock, pen and touch samples, typed mutation batches, CSS, SVG, MathML, events, ARIA, observers, editing, hydration, templates and open shadow roots | Scroll-driven timelines |
| Forms and lifecycle | FormData, validation, native submission, selection, page events and history state | Multipart streaming |
| HTTP | Buffered and streaming Fetch, incremental SSE, streaming uploads, EventSource, WebSocket details and WebTransport streams, groups and datagrams | Live HTTP/3 interoperability tests |
| Storage | IndexedDB transactions, OPFS, user-selected files and directories, Web Storage, Blobs, file inputs and downloads and offline caches | Cache policy belongs to the application |
| Graphics | Canvas 2D, Path2D, OffscreenCanvas, ImageBitmap, WebGL and WebGPU | General GPU pipelines and extension-specific APIs |
| Media | Playback, capture, Web Audio, worklets and recording, WebRTC, screen capture and WebCodecs streams and frame metadata | Hardware-dependent codec profiles |
| Workers | Dedicated and shared workers, managed windows, MessageChannel, BroadcastChannel, transferable buffers and Web Locks | Pools and worker deployment policy belong to the application |
| Identity and devices | Clipboard, gamepad haptics, MIDI, fullscreen, media preferences, passkeys, Web Crypto and permissions and device APIs | Device-specific protocols |
| Internationalization | Formatting, collation, plural categories and segmentation | Locale-specific application policy |
| Diagnostics | User, resource, navigation and paint timing, performance observations | Browser-specific entry details |

## Standards audit

Run the [local inventory tool](../tools/web-coverage/README.md) to search
the reference declarations and compare them with the library. The
reference snapshot uses `@webref/idl` 3.88.3 and `@webref/events`
1.30.1. It contains 349 IDL sources, 2,854 named definitions and 13,996
member groups and event targets.

The [application plan](browser-applications.md) tracks the remaining review
and cross-engine tests. Run the audit for current totals by family.
The initial [review](https://github.com/skylerberg/strat/pull/3910)
counted 578 operations, attributes, constructors and target events.
The expanded review includes constants and collection declarations.
For example, WebGL numerical constants use a single runtime lookup.
Each constant has a separate row. Counts measure the scope of the
review, not browser conformance.

The [ledger](../tools/web-coverage/reviews.mjs) distinguishes direct
bindings, partial bindings, missing operations and intentional exclusions.
An unreviewed declaration has no decision. The audit rejects an unreviewed
member on a selected interface. It checks individual operations on other
interfaces without claiming those interfaces are complete.

## Windows and messages

Call `open_window` during user activation. The popup flag requests a
compact window. The browser can deny it. Each instance can own 32 windows.
Use `focus_window` to request focus and `window_closed` to check whether a
child closed itself. Release the handle with `close_window` even after
the child closes. Teardown closes owned windows and their ports.

`window_port` binds a child, opener, parent or named frame to an exact
HTTP(S) origin. Supply iframe elements by name in the host option
`frames`. Only same-origin URLs are available by default. Grant specific
trusted origins in `windowOrigins` to open or message other origins.
A window with an opener can interact with its opener under browser rules.
Do not grant untrusted origins. Messages must match both source and origin.
A text port translates UTF-8 bytes to and from JavaScript strings.
A byte port exchanges Uint8Array messages and accepts ArrayBuffer.
Use `post`, `next_message` or `poll_message`, and `close_port`.
Window ports do not support transferring ownership of buffers.

## Workers and communication

Resource IDs identify entries in one instance. Copies share the same lifetime. Treat all packages with access to a resource operation in that instance as trusted to use it. An opaque record does not isolate mutually untrusted packages. Give separate instances their own host options when authority differs. An unrecognized host exception or malformed result yields `HostFailure`. The host maps `TypeError` to `Invalid` for argument errors. An internal JavaScript bug that throws the same exception can also surface as `Invalid`.

Replace the former `modules` option with separate maps of trusted same-origin URLs by name. Use `workers` for dedicated and shared workers, `audioWorklets` for processors and `serviceWorkers` for registrations. Each grant applies only to that map. The host controls the worker entry point and the capabilities supplied to its own instance. No callbacks, DOM root, namespace or Wasm memory are inherited. The [example bootstrap](../tools/wasm-check/worker-entry.mjs) loads a Strat module for both worker kinds.

Use `start_worker` with a registered module name, kind and worker name. On the worker side, call `parent_port` and post a ready message before the parent sends work. For shared workers pass the connecting MessagePort to the factory as `parentPort`. Closing a dedicated worker port terminates its worker. Closing a shared worker connection detaches just that port.

`channel` returns two connected ports. `broadcast` and `acquire_lock` require a nonempty `storageNamespace`. Release locks explicitly. Cancellation stops a pending lock request. Teardown releases outstanding locks and ports.

`post` copies the supplied bytes out of Wasm memory. `transfer_buffer` creates an independent, transferable ArrayBuffer. Successful `transfer` invalidates every copy of the sender handle. A failed transfer leaves the buffer available for retry or `release_buffer`. Broadcast ports only copy. Inboxes, unread stream tails and pending transfer buffers share a 32 MiB budget per instance. Inboxes and transfers report `Overflow` when exhausted. Stream tails retain their existing 16 MiB limit and report `TooLarge` at either limit. Each instance admits 128 ports and 64 pending transfer buffers. Messages have a 1 MiB limit. Poll with `poll_message` or suspend with `next_message`. The inbox bounds queued messages by count and bytes. Use `close_port` after an overflow.

## Audio and recording

Open an audio context on a user gesture. Use `run_audio` to resume or suspend it. Assign node IDs per context, reserving zero for `speakers`. `audio_command` builds oscillators, gain and filter nodes, stereo panners, samples and worklet nodes. Schedule starts, stops and parameter automation in seconds against `audio_time`. Release unused nodes and decoded clips. Each context supports up to 1,024 nodes and 128 clips. Close it with `close_audio`.

Use `audio_source` with `AudioSource.Element` for a mounted audio or video element. `Stream` selects its attached media stream. `Track` takes a zero-based index into the stream's audio tracks. A browser without the selected source factory returns `Unsupported`. Creating a source never requests capture. Removing the element releases the node. Releasing a node also detaches the removal callback so applications can reuse the ID.

Inspect the destination channel limit with `audio_info` and a node's context and channel configuration with `node_info`. Configure the channel count, count mode and interpretation independently. `ConnectParameter` routes a node output to an audio parameter. Use `DisconnectParameter`, `DisconnectOutput` or `DisconnectRoute` to remove a particular connection.

`ListenerPosition` and `ListenerOrientation` update the context's spatial listener. For individual axes, read `listener_info` and schedule changes with `automate_listener`. Where available, `playback_stats` snapshots underrun, duration and latency metrics. `reset_latency` resets the latency measurements.

`load_worklet` loads a host-approved processor module by name. Run deadline-sensitive processing inside the processor. The application controls its graph from Strat. No Strat invocation runs on the audio render thread.

`record_audio` records a graph node. `record_capture` records an existing capture with a separate grant. Neither starts the microphone. Choose a MIME type and a positive chunk interval in milliseconds. Read the returned body concurrently with capture, or pass it to `copy_to`. Call `stop_recording` and drain to EOF to keep the final chunks. Closing the body abandons them. A slow consumer can receive `Overflow` after 4 MiB of queued data or 64 pending conversions.

## MIDI

Request `request_midi` on a user gesture. Enable system exclusive messages only for devices that need them. `midi_info` returns the granted system exclusive flag and input and output port descriptors. Use `set_midi_port` with the direction, port ID and desired open state. Opening an input subscribes to its messages. Poll with `poll_midi` or wait with `next_midi`. The queue combines port state changes with timestamped message bytes. Close and reopen the session after queue overflow.

`send_midi` accepts a nonempty byte list up to 1 MiB and a performance timestamp in milliseconds. Zero sends immediately. `clear_midi` discards scheduled output. `close_midi` detaches listeners, wakes waiters and initiates port closure. The [workbench arpeggiator](../examples/browser-workbench/instrument.strat) opens the first connected input on request. A note-on message transposes the major chord and sets its volume.

## Hydration and editing

Give `hydrate` a list of bindings for existing markup. Each path is a nonempty list of zero-based child node indexes relative to the root. Whitespace text nodes count. Set the expected name to the element local name or `#text`. The library checks all paths before claiming the root. A mismatch returns `Invalid` without clearing content or resetting form values. Successful hydration gives the instance ownership of the entire subtree until unmount.

Use `attach_shadow` on a managed child to assign a node ID to an open shadow root. Append children there or clone a host-supplied trusted template from the `templates` option. Template paths are relative to its fragment. For custom elements, register the definition in the host and supply its name in the `elements` option. Only enable elements whose constructors and callbacks the host trusts.

`Editing` covers contenteditable modes, selection endpoints, range text and rectangles, and text replacement within a single text node. Use UTF-16 offsets for text and child indexes for elements. Read selections only when both endpoints have managed IDs. Browser edits can create new nodes without IDs. Use `text_content` to resynchronize. Listen to `beforeinput` with a named listener for typed edit data. Group computed-style and scroll reads before mutations to avoid repeated layout.

## Focus, events and display

`active_element` reports document focus. `element_from_point` takes viewport coordinates in CSS pixels. Both return `None` for elements outside the mounted tree and elements without a managed ID.

`DispatchCustom` creates and dispatches a custom event on a managed element. Set bubbling, cancellation and composition independently. Use a named listener and inspect `Detail.Custom`. The host copies strings and byte arrays and serializes other JSON-compatible data. Empty detail represents null. Cyclic objects and other values without a JSON representation deliver `Detail.Simple`. Dispatching invalid JSON fails batch validation.

`visual_viewport` reads the visible width, height, offsets, page position and zoom scale. `watch_visual_viewport` reports resize, scroll and scroll-end snapshots. Adjacent updates of the same continuous event coalesce. `matches_media` checks a CSS media query once. `watch_media` reports the normalized query and match state on each change. Poll or await these observations through the subscription API and call `unsubscribe` when finished.

## Forms and page lifecycle

Grant `Forms` for validation, reset and ordered form data. Bind the form and its associated controls. Repeated field names remain separate. File entries carry Blob handles that the application should close. The host bounds a snapshot to 1,024 entries and 1 MiB of text and metadata. Grant `request_submit` separately for explicit same-origin native submission. Validation and submit listeners can still veto it.

`watch_page` registers a passive window or document listener. Use `next_observation` or `try_next_observation` to receive a `Page` snapshot with visibility, connectivity, focus, pixel ratio and the persisted flag. Unsubscribe explicitly. These subscriptions survive unmount. `push_state` and `replace_state` accept at most 1 MiB of bytes. `history_state` returns `Invalid` for another application's incompatible state.

## Files and clipboard

Call `pick_files`, `pick_save_file` or `pick_directory` during user activation. Start with `all_files` or `default_location`. A location can name a well-known directory or refer to a previous selection. A file filter maps MIME types to extension lists. Each selected entry carries its name, kind and a handle. Each instance can hold 1,024 handles. Use `release_handle` when finished.

`directory_entries` returns up to 65,536 names and kinds. A listing beyond the requested limit returns `TooLarge`. Pass a single name to `child_handle` to open or create a file or subdirectory. `resolve_entry` returns the relative path of a descendant. `same_entry` compares identities. `remove_entry` requires an explicit choice about recursive deletion.

Use `file_permission` to check access. If the browser reports `Prompt`, use `request_file_permission` during user activation. A read grant can coexist with a denied write. The browser checks access again on each operation. `store_handle` saves a structured clone in an open IndexedDB database. Handle names and byte record keys occupy separate key spaces. After `load_handle`, check access again. `forget_handle` deletes the stored reference. It leaves the file and any live handles intact.

`file_blob` takes a snapshot. `begin_file_write` creates a writable destination. Choose whether to preserve existing bytes. Use `seek_file` and `truncate_file` between writes, then `finish` or `abort`. File offsets must fit a JavaScript safe integer. Close blobs and destinations independently of their original handles.

In a dedicated worker, `open_sync_file` asynchronously acquires an exclusive OPFS file in the configured storage namespace. Once open, `read_sync_file` and `write_sync_file` transfer up to 65,536 bytes per call. An absent offset selects the current position. Inspect the returned count, flush writes and call `close_sync_file`. Each instance can hold 32 synchronous files.

`read_clipboard_items` reads every representation under one aggregate payload limit. Pass an empty list to use the browser's default sanitization. `write_clipboard_items` accepts multiple MIME representations per item. Include a standard text representation alongside a custom type such as `web application/x-example`. Check `clipboard_supports` when available. Browsers and operating systems can restrict formats, presentation styles and item counts.

## Offline applications

Grant `register_service` to register a trusted service worker module from the `serviceWorkers` option. The script directory determines the default scope. `release_service` releases a local handle. Only `unregister_service` removes the registration. Registration can persist beyond cancellation or teardown. Install, activate, fetch, push and background sync handlers run in the host service worker module.

Use `CacheStorage` for explicit same-origin GET entries. Cache names use the storage namespace prefix `strat:<length>:<namespace>:`, with length in UTF-16 units. Cache values are limited to 16 MiB. Cache storage does not intercept network requests by itself. A service worker must decide which requests it can safely serve from cache.

Request notification permission during a user gesture. Use an active registration to show notifications, request a user-visible push subscription or register a background sync tag. Pass the public application server key as bytes. Treat the resulting subscription JSON as private. Browser policy can deny any of these operations.

## Graphics

Pass the existing canvas commands to `draw_offscreen`. Use SVG path strings to fill, clip, stroke and hit test. `snapshot` transfers the current image to a Bitmap and leaves a fresh canvas backing store. `decode_bitmap` accepts a Blob. Close offscreen and bitmap handles explicitly. Offscreen drawings that reference DOM images need a mounted document.

WebGL supports color texture framebuffers, WebGL 2 vertex arrays and instanced draws. WebGPU uses an explicitly requested device. `compute_gpu` runs a WGSL entry point named main with a single read-write storage buffer at group zero and binding zero. The byte count must be a multiple of four up to 16 MiB. `render_gpu` uses vertex and fragment entry points with no bound resources. Close the device when done. Handle unavailable adapters separately from unsupported browsers.

## Real-time media

Use `media_devices` to enumerate devices. `start_screen` prompts separately for display capture. Stop it with `stop_capture`. Apply video constraints to a captured track or switch an existing video element into picture-in-picture.

Use `open_peer` for ICE server URLs or `configured_peer` for grouped URLs, TURN credentials, ICE policy, bundle policy and candidate pool size. Read the configuration with `peer_configuration` and update it with `configure_peer`. Browsers restrict changes after negotiation starts. Keep credentials out of logs.

Publish existing tracks, attach a remote stream to a mounted media element and exchange complete offer and answer SDP through application signaling. Local descriptions wait for ICE gathering. Add a track or a negotiated data channel before creating an offer. Configure the same channel ID at both ends. Use the messaging API and handle `Busy` before the channel opens. Close the peer to release its channels and outputs. Signaling and TURN credentials are application concerns.

`encode_frame` and `decode_frame` exchange individual self-contained video keyframes with Bitmap handles. Select a browser-supported codec with in-band configuration. This interface does not multiplex video or audio into a container.

## Animations and fonts

`animate` accepts ordered keyframes, CSS property names and timing on the document timeline. Use two frames for a transition. Values follow ordinary DOM styling restrictions. Control playback, update the rate, seek in milliseconds, wait for completion and optionally commit styles. Releasing the animation or removing its element cancels it. A cancelled wait leaves playback alone.

Load a FontFace from font bytes with a family, weight and style. `font_available` checks whether the requested text can render without waiting for a font load. `fonts_ready` waits for the document font set. Release each font to remove it from the set.

## Identity and permissions

Query a `Permission` before prompting where a browser supports the descriptor. WebAuthn creation and assertion calls use Credential Management with the standard WebAuthn JSON format. Obtain fresh options from the relying party and return the resulting credential JSON to that server for verification. `prevent_silent_access` resets silent mediation. Browser support for conditional mediation and the JSON conversion methods varies.

The Web Crypto bindings provide SHA-2 digests and instance-scoped, nonextractable AES-GCM keys. `seal` chooses a fresh random 96-bit IV and returns it alongside the ciphertext and authentication tag. Pass the same associated bytes to `unseal`. Release keys explicitly. Keys cannot be recovered after release or instance shutdown.

## Advanced networking

`upload` sends a body cursor using half-duplex Fetch, omitting credentials and rejecting redirects. Close the source on setup failure. Once transmission begins the request owns it. Read the response with the ordinary body API. Browser and server protocol support are required.

Use `event_source` for browser-managed GET reconnection, named events and last-event IDs. Use the incremental HTTP parser for POST. Close subscriptions explicitly. `socket_info` reports negotiated protocol, extensions and queued outgoing bytes. `socket_event` consumes the same queue as receive and includes peer closure details.

`open_transport` requests an HTTPS WebTransport session. Each `transport_stream` gives a readable body and a writable destination. Finish or abort writes, close unread bodies and close the transport. The server must support WebTransport.

For explicit connection options, start with `TransportOptions.new()` and call `connect_transport`. Configure protocols, headers, reliability, connection pooling, congestion control, stream limits and the datagram readable type. Check `reliable_only_supported` where available. `transport_headers` returns optional response headers with a 64 KiB limit. Read or update the anticipated concurrent incoming stream counts with `stream_limits` and `set_stream_limits`.

## Internationalization

Use a BCP 47 locale tag or an empty string for browser defaults. Format numbers, currencies, units, percentages, relative time and Unix milliseconds in a named time zone. Select ordinal or cardinal plural categories and compare strings with locale sensitivity and numeric sorting. Segment boundaries use Strat UTF-8 byte offsets. Each call returns at most 16,384 segments. The browser owns the locale data and the instance caches up to 32 formatters.

## Device and OS integration

Grant device access separately. Query position or subscribe to location and vector sensor updates. Poll connected gamepads, share a title, text and an optional HTTP(S) URL, observe screen orientation, request an orientation lock or acquire a screen wake lock. Visibility and browser policy can revoke locks.

Bluetooth binds a selected GATT service and characteristic. USB and HID requests require explicit vendor and product IDs. Use bounded endpoint transfers and HID reports. Serial exposes the same body and destination as a transport stream. Close each peripheral explicitly. Browser permission prompts require an appropriate browsing context and user gesture. Device protocols and permission UX remain application responsibilities.

`gamepads` returns connected controllers at their original indices. Subscribe with `watch_gamepads` for connection and disconnection snapshots including the controller timestamp. Query `gamepad_effects` before selecting dual or trigger rumble. `play_gamepad_effect` takes delay and duration in milliseconds and magnitudes from zero through one. It reports completion or preemption. `reset_gamepad` stops active effects. Controller and browser support vary.

## Diagnostics

Use `mark` and `measure_between` for named intervals. Read timestamps and durations in milliseconds relative to the browser time origin. Clear marks and measures by name after use. These names share a document timeline.

`timing_entries` snapshots marks, measures, resources, navigation or paint entries up to a limit of 1,024. `observe_performance` also handles long tasks, event timing, largest contentful paint and layout shifts when the browser supports them. Set buffered to request retained entries. Poll or await the subscription and unsubscribe on completion. Entry names can contain URLs. Remove sensitive fields before sharing diagnostics.


## Transport lifecycle

Use `create_send_group` to group outgoing streams in a session. Pass `SendOptions` to `open_sender` or `open_stream` to select a group, signed 32-bit send order and whether to wait for available stream capacity. `send_group_stats` returns written, sent and acknowledged bytes. `release_send_group` discards the local reference. Closing the session releases remaining groups.

Use `accept_body` and `accept_stream` to pull incoming streams. An end to the incoming stream list returns `None`. Use `create_sender` for outbound bytes without a return stream. A concurrent wait on the same incoming stream list returns `Busy`. Datagrams preserve message boundaries, including empty messages. Each send waits for the writer and checks the negotiated size.

`end_transport` requests closure with a code and reason and releases child streams. Read `transport_closed` for the outcome and call `close_transport` to release the session handle. A peer-closed session also retains its closure details until release. The local browser test substitutes a transport with real Web Streams. Live HTTP/3 interoperability requires a compatible endpoint.

## Offline audio

Create a graph with `offline_audio`. Schedule nodes and parameter curves against the context clock, then call `render_audio` once to store the result under a clip ID. Read at most 65,536 Float32 samples from one channel per call. A context accepts up to 16,777,216 samples across channels. Poll for audio notices before starting playback if you need notifications. Stop using a context after closing it.

## Persistent codecs

Check the configuration before opening a codec. Submit frames or encoded packets, and poll or await outputs. Timestamps use microseconds. A queue with 64 pending inputs returns `Busy`. Drain output during long jobs. Output is bounded by 256 items, 16 MiB of encoded data and the instance limit of 128 frames. Close each received frame independently. Reset discards unclaimed output and requires reconfiguration. Flush completes submitted work without releasing the codec. Packet descriptions can initialize a decoder. Pass the description when configuring it. The decoder does not automatically reconfigure on submission.

`video_info` reports nullable color primaries, transfer, matrix and full-range status. `video_metadata` returns `Unsupported` when the browser lacks the metadata method. Otherwise it returns JSON properties and an optional segmentation mask. Close that bitmap independently of the frame.

## Peer negotiation

Poll a peer once before negotiating to subscribe to events. `begin_description` returns local SDP without waiting for ICE gathering. Exchange candidate snapshots separately with `add_candidate`. An absent candidate signals the end of gathering. Choose `local_description` instead for complete SDP. Inspect the current and pending descriptions, state, transceiver directions and track IDs. Transceiver indexes belong to one peer and survive changes to the ordering of its transceivers.

Inspect `sender_capabilities` before selecting codecs. `sender_encodings` reads the encoding layers for a transceiver index. Preserve the order, count and RID of these layers when calling `set_sender_encodings`. Adjust active flags, bitrate limits, frame rate, resolution scaling and priorities. Browser support varies. Use `replace_track` to select a track by index from a managed capture or pass `None` to detach the current track. `set_sender_streams` sets the stream associations. Inspect sender-specific statistics with `sender_stats`.

`rtp_extensions` reads proposed or negotiated header extensions. `set_rtp_extensions` updates the proposed list on supporting browsers. `sender_tones` reports DTMF support and the remaining tone buffer. `insert_tones` schedules a sequence on an audio sender. Read the current DTLS state with `sender_transport_state`. Inspect SCTP limits with `sctp_info` and data channel priority with `channel_priority`.

Use `create_channel` for in-band negotiation. The receiving peer must subscribe before the remote channel arrives. Set the low-water threshold to receive buffer notifications. The event queue is bounded, so close and rebuild a peer after overflow. Statistics expose individual report IDs, timestamps, types and JSON payloads. Treat SDP, candidates and diagnostics as sensitive.

## WebGL inspection and state

Use `webgl.Command.Apply` for lower-level state changes inside an existing command batch. `gl_query` accepts a typed inspection and returns a tagged value. `Constant` resolves a WebGL enum name to its numeric value. Resource IDs live in separate tables per kind and canvas. Explicit creation rejects duplicate IDs. Managed handles support buffers, shaders, programs, textures, framebuffers, renderbuffers, vertex arrays, transform feedback, samplers, queries and fences.

Use independent shader creation and linking for pre-link attribute bindings and transform feedback. The original Link helper still manages its own shaders. Typed byte uploads do not cover all pixel source overloads. Querying an extension enables it and reports availability. Extension-specific methods need their own bindings.

## Managed WebGPU resources

Pass power preference, fallback selection, feature names and required limits to `gpu_device`. `gpu_info` reports adapter or device features and scalar limits. `gpu_submit` creates resources under IDs that are local to the device and resource type. Supply standard GPU usage masks. Resource commands cover buffers, 2D textures, bitmap copies, samplers, shaders, bind groups, automatic or explicit layouts, compute dispatch and vertex draws.

Configure a canvas explicitly before selecting it as a draw target. Batch validation errors return `Failed`. Earlier commands may already have executed. Release affected resources before retrying. `gpu_sync` waits for queued work. Read up to 16 MiB from a COPY_SRC buffer with four-byte alignment. Start `gpu_lost` before a possible loss to obtain its reason. Close the device to release its resources.

Use `Binding.ExternalTexture` to import a mounted video or a managed video frame when creating a bind group. Submit the draw in the same batch for a video element. Keep a video frame open until the application finishes using its texture. `gpu_canvases` lists the configured nodes of a device. Subscribe with `watch_gpu_errors` to receive uncaptured errors and unsubscribe when finished.

`RenderBundle` records a list of draws for one color format. `ExecuteBundles` renders a list of bundles into a matching target. The pass can enclose those draws in one occlusion query and write timestamps at the beginning and end. Request the `timestamp-query` feature before using timestamp queries. Create a `QuerySet` of the appropriate type, then use `ResolveQueries` to write the results into a QUERY_RESOLVE buffer. Include COPY_SRC to read the results with `gpu_read`.

## WebUSB

Use `usb_devices` to enumerate previously authorized devices. `choose_usb` asks the user to select a device and supports inclusion and exclusion filters. Inspect the descriptor before selecting a configuration, claiming an interface and switching its alternate setting. Grant control, bulk and isochronous transfers separately. A completed request can report a stall or babble. Check the returned status, including each packet status in an isochronous batch. The earlier `usb_read` and `usb_write` convenience operations still treat non-success statuses as errors.

Release claimed interfaces and await `close_usb` to close the device. Use `close_device` to discard the handle. `forget_usb` has a separate grant because it revokes permission. The browser suite uses a substitute USB device and never requests hardware access.
