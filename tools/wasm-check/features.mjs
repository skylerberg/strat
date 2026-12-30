export const featureSource = `
import standard.http
import standard.browser.usb
import standard.browser.webgpu
import standard.browser.webgl
import standard.browser.canvas
import standard.browser
import standard.tasks

public fun popup_exchange(origin: String) -> Bool
  can browser.open_window, browser.close_window, browser.window_port, browser.window_closed,
    browser.focus_window, browser.Messaging, panic
{
  val handle = browser.open_window("/popup", true).expect("open child")
  val peer = browser.WindowTarget.Opened(handle)
  val port = browser.window_port(peer, origin, browser.WindowFormat.Text).expect("bind child")
  val wildcard = browser.window_port(peer, "*", browser.WindowFormat.Bytes)
  val external = browser.open_window("https://untrusted.invalid", false)
  val ready = browser.next_message(port)
  val focused = browser.focus_window(handle)
  val sent = browser.post(port, [52, 50])
  val reply = browser.next_message(port)
  val open = browser.window_closed(handle)
  val released = browser.close_window(handle)
  ready == Ok([79, 75]) && sent.is_ok() && reply == Ok([52, 50]) &&
    wildcard is Err(Invalid) && external is Err(Denied) && focused.is_ok() &&
    open == Ok(false) && released.is_ok() && browser.poll_message(port) is Err(Closed)
}

public fun frame_exchange(origin: String) -> Bool can browser.window_port, browser.Messaging, panic {
  val target = browser.WindowTarget.Frame("child")
  val port = browser.window_port(target, origin, browser.WindowFormat.Bytes).expect("frame")
  val sent = browser.post(port, [1, 0, 255])
  val reply = browser.next_message(port)
  browser.close_port(port).is_ok() && sent.is_ok() && reply == Ok([1, 0, 255]) &&
    browser.window_port(browser.WindowTarget.Frame("missing"), origin, browser.WindowFormat.Text) is Err(Denied)
}

public fun listen_parent() -> Bool can browser.parent_port { browser.parent_port().is_ok() }

public fun receive_ready() -> Bool can browser.parent_port, browser.next_message, tasks.Run, panic {
  val port = browser.parent_port().expect("parent")
  concurrent {
    { if browser.next_message(port) != Ok([42]) { panic("lost queued message") } }
    return true
  }
  false
}

public fun unmounted_form() -> Bool can browser.form_data {
  browser.form_data(browser.root, None) is Err(Closed)
}

public fun transfer_bytes() -> Bool can browser.channel, browser.Messaging, browser.Transfers, panic {
  val pair = browser.channel().expect("channel")
  val buffer = browser.transfer_buffer([0, 255]).expect("buffer")
  browser.transfer(pair.first, buffer).expect("move")
  val moved = browser.transfer(pair.first, buffer) is Err(Closed)
  val bytes = browser.next_message(pair.second)
  val _ = browser.release_buffer(buffer)
  val _ = browser.close_port(pair.first)
  val _ = browser.close_port(pair.second)
  moved && bytes == Ok([0, 255])
}

public fun worker_entry() can browser.parent_port, browser.Messaging, panic {
  val port = browser.parent_port().expect("parent port")
  browser.post(port, [1]).expect("ready")
  val bytes = browser.next_message(port).expect("input")
  browser.post(port, bytes.map(fun(byte) { 255 - byte })).expect("output")
}

public fun worker_test(shared: Bool) -> Bool can browser.start_worker, browser.Messaging, panic {
  val kind = if shared { browser.WorkerKind.Shared } else { browser.WorkerKind.Dedicated }
  val worker = browser.start_worker("compute", kind, "test").expect("start worker")
  if browser.next_message(worker) != Ok([1]) { return false }
  browser.post(worker, [44]).expect("send")
  val result = browser.next_message(worker)
  browser.close_port(worker).expect("terminate")
  result == Ok([211]) && browser.poll_message(worker) is Err(Closed)
}

public fun channel_test() -> Bool can browser.broadcast, browser.Messaging, panic {
  val sender = browser.broadcast("status").expect("sender")
  val receiver = browser.broadcast("status").expect("receiver")
  browser.post(sender, [1, 2]).expect("send")
  val message = browser.next_message(receiver)
  val _ = browser.close_port(sender)
  val _ = browser.close_port(receiver)
  message == Ok([1, 2])
}

public fun locked() -> Bool can browser.acquire_lock, browser.release_lock, panic {
  val lock = browser.acquire_lock("edit", browser.LockMode.Exclusive).expect("acquire")
  browser.release_lock(lock).is_ok()
}

public fun listener_graph() -> Bool
  can browser.Audio, browser.audio_info, browser.node_info, browser.listener_info, browser.automate_listener, panic
{
  val context = browser.open_audio().expect("context")
  val info = browser.audio_info(context).expect("audio info")
  val gain = browser.AudioNode(1)
  val source = browser.AudioNode(2)
  browser.audio_command(context, browser.AudioCommand.Gain(gain)).expect("gain")
  browser.audio_command(context, browser.AudioCommand.Constant(source)).expect("source")
  browser.audio_command(context, browser.AudioCommand.ChannelCount(node: gain, count: 1)).expect("mono")
  browser.audio_command(context, browser.AudioCommand.ChannelMode(node: gain, mode: browser.ChannelMode.Explicit)).expect("mode")
  browser.audio_command(context, browser.AudioCommand.ChannelInterpretation(
    node: gain, interpretation: browser.ChannelInterpretation.Discrete)).expect("discrete")
  val node = browser.node_info(context, gain).expect("gain channels")
  if node.context != context || node.channels != 1 || node.mode != "explicit" || node.interpretation != "discrete" { return false }
  browser.audio_command(context, browser.AudioCommand.ConnectParameter(
    source, destination: gain, parameter: browser.AudioParameter.Gain, output: 0)).expect("modulate gain")
  browser.audio_command(context, browser.AudioCommand.DisconnectParameter(
    source, destination: gain, parameter: browser.AudioParameter.Gain, output: Some(0))).expect("stop modulation")
  browser.audio_command(context, browser.AudioCommand.Connect(source, destination: gain)).expect("connect")
  browser.audio_command(context, browser.AudioCommand.DisconnectRoute(
    source, destination: gain, output: 0, input: Some(0))).expect("disconnect route")
  val axis = browser.ListenerParameter.ForwardZ
  browser.audio_command(context, browser.AudioCommand.ListenerPosition(x: 1, y: 2, z: 3)).expect("listener position")
  browser.audio_command(context, browser.AudioCommand.ListenerOrientation(
    x: 0, y: 0, z: -1, up_x: 0, up_y: 1, up_z: 0)).expect("listener orientation")
  browser.automate_listener(context, axis, browser.Automation.Value(-0.5)).expect("listener direction")
  val direction = browser.listener_info(context, axis).expect("listener parameter")
  browser.close_audio(context).is_ok() && info.sample_rate > 0 && direction.value == -0.5
}

public fun stats_test() -> Bool can browser.Audio, browser.playback_stats, browser.reset_latency, panic {
  val context = browser.open_audio().expect("context")
  val stats = browser.playback_stats(context).expect("playback stats")
  val reset = browser.reset_latency(context)
  browser.close_audio(context).is_ok() && reset.is_ok() && stats.underrun_duration == 3.5 &&
    stats.underrun_events == 7 && stats.total_duration == 42 && stats.average_latency == 0.25 &&
    stats.minimum_latency == 0.125 && stats.maximum_latency == 0.5 && browser.playback_stats(context) is Err(Closed)
}

public fun media_sources(track_supported: Bool) -> Bool
  can browser.hydrate, browser.unmount, browser.apply, browser.Audio, browser.audio_source, panic
{
  val element = browser.NodeId(1)
  val stream = browser.NodeId(2)
  browser.hydrate([
    browser.Binding(id: element, path: [0], expected: "audio"),
    browser.Binding(id: stream, path: [1], expected: "audio"),
  ]).expect("audio elements")
  val context = browser.open_audio().expect("audio context")
  val file = browser.AudioNode(1)
  val channel = browser.AudioNode(2)
  val track = browser.AudioNode(3)
  browser.audio_source(context, file, browser.AudioSource.Element(element)).expect("media element source")
  browser.audio_source(context, channel, browser.AudioSource.Stream(stream)).expect("stream source")
  val selected = browser.audio_source(context, track, browser.AudioSource.Track(element: stream, index: 0))
  if track_supported && !selected.is_ok() {return false}
  if !track_supported && !(selected is Err(Unsupported)) {return false}
  browser.audio_command(context, browser.AudioCommand.Release(channel)).expect("release stream")
  browser.audio_command(context, browser.AudioCommand.Gain(channel)).expect("reuse node ID")
  var batch = browser.Batch.new()
  batch.push(browser.Command.Remove(id: stream))
  browser.apply(batch).expect("remove stream element")
  browser.audio_command(context, browser.AudioCommand.Release(channel)).is_ok() &&
    browser.audio_command(context, browser.AudioCommand.Release(track)) is Err(Invalid) &&
    browser.unmount().is_ok() && browser.audio_command(context, browser.AudioCommand.Release(file)) is Err(Invalid) &&
    browser.close_audio(context).is_ok()
}

public fun midi_test() -> Bool can browser.Midi, panic {
  val access = browser.request_midi(false, true).expect("MIDI access")
  val info = browser.midi_info(access).expect("MIDI ports")
  if info.sysex || info.ports.length() != 2 {return false}
  val Some(port) = info.ports.first() else {return false}
  if port.name != Some("Keyboard") || port.version != None || !(port.kind is Input) {return false}
  browser.set_midi_port(access, browser.MidiKind.Input, "keys", true).expect("open keyboard")
  if !(browser.poll_midi(access) is Ok(Some(StateChanged(input))) && input.connection is Open) {return false}
  if !(browser.send_midi(access, "missing", [144, 60, 100], 123.0) is Err(Unavailable)) {return false}
  if !(browser.send_midi(access, "synth", [], 123.0) is Err(Invalid)) {return false}
  browser.send_midi(access, "synth", [144, 60, 100], 123.0).expect("schedule note")
  val Ok(Message(input, timestamp_ms, data)) = browser.next_midi(access) else {return false}
  if input != "keys" || timestamp_ms < 0 || data != [144, 60, 100] {return false}
  browser.clear_midi(access, "synth").expect("clear output")
  browser.set_midi_port(access, browser.MidiKind.Input, "keys", false).expect("close keyboard")
  browser.close_midi(access).is_ok() && browser.poll_midi(access) is Err(Closed)
}

public fun audio_test() -> Bool can browser.Audio, browser.record_audio, browser.stop_recording, browser.read_into, browser.close_body, panic, run_forever {
  val context = browser.open_audio().expect("context")
  val source = browser.AudioNode(1)
  val gain = browser.AudioNode(2)
  val time = browser.audio_time(context).expect("clock")
  browser.audio_command(context, browser.AudioCommand.Oscillator(node: source, wave: browser.Wave.Sine)).expect("oscillator")
  browser.audio_command(context, browser.AudioCommand.Gain(gain)).expect("gain")
  browser.audio_command(context, browser.AudioCommand.Connect(source, destination: gain)).expect("connect")
  browser.audio_command(context, browser.AudioCommand.Set(node: gain, parameter: browser.AudioParameter.Gain, value: 0.0, time)).expect("mute")
  browser.audio_command(context, browser.AudioCommand.Start(node: source, time)).expect("schedule")
  val recording = browser.record_audio(context, gain, mime: "audio/webm", interval_ms: 100).expect("record")
  browser.stop_recording(recording.body).expect("stop")
  var bytes: List[UInt8] = []
  while browser.read_into(recording.body, ref bytes, max_bytes: 1).expect("audio read") != 0 {}
  browser.close_audio(context).is_ok() && browser.audio_time(context) is Err(Closed) && bytes == [1, 2, 3]
}

public fun edit_test() -> Bool can browser.hydrate, browser.Editing, browser.LayoutAccess, browser.clone_template,
  browser.attach_shadow, browser.text_content, browser.read_value, browser.unmount, panic {
  val editor = browser.NodeId(1)
  val text = browser.NodeId(2)
  val control = browser.NodeId(3)
  val host = browser.NodeId(4)
  val shadow = browser.NodeId(5)
  val caption = browser.NodeId(6)
  if !(browser.hydrate([browser.Binding(id: editor, path: [0], expected: "button")]) is Err(Invalid)) { return false }
  browser.hydrate([
    browser.Binding(id: editor, path: [0], expected: "div"),
    browser.Binding(id: text, path: [0, 0], expected: "#text"),
    browser.Binding(id: control, path: [1], expected: "input"),
    browser.Binding(id: host, path: [2], expected: "section"),
  ]).expect("hydrate")
  browser.editable(editor, browser.Editable.PlainText).expect("editable")
  val range = browser.Selection(anchor: browser.Point(node: text, offset: 3), focus: browser.Point(node: text, offset: 1))
  browser.select_range(range).expect("select")
  if browser.range_text(range) != Ok("bc") || browser.selection() != Ok(Some(range)) { return false }
  browser.replace_text(text, start: 1, end: 3, text: "d").expect("edit")
  browser.attach_shadow(host, shadow).expect("shadow")
  browser.clone_template("badge", shadow, [browser.Binding(id: caption, path: [0], expected: "span")]).expect("clone")
  browser.text_content(caption) == Ok("Badge") && browser.read_value(control) == Ok("draft") &&
    browser.text_content(editor) == Ok("ad") && browser.computed_style(editor, "display") == Ok("block")
}

public fun detach() -> Bool can browser.unmount { browser.unmount().is_ok() }

public fun form_test() -> Bool can browser.hydrate, browser.Forms, browser.request_submit, panic {
  val form = browser.NodeId(1)
  val field = browser.NodeId(2)
  browser.hydrate([
    browser.Binding(id: form, path: [0], expected: "form"),
    browser.Binding(id: field, path: [0, 0], expected: "input"),
  ]).expect("bind form")
  browser.set_validity(field, "invalid").expect("custom validity")
  if browser.validate(form, false) != Ok(false) || !(browser.validity(field) is Ok(state) && state.custom_error) { return false }
  browser.set_validity(field, "").expect("clear validity")
  if browser.form_data(form, None) != Ok([browser.FormEntry.Text(name: "query", value: "edited")]) { return false }
  browser.request_submit(form, None).expect("request submission")
  browser.reset_form(form).is_ok()
}

public fun watch() -> Bool can browser.watch_page, browser.next_observation, browser.unsubscribe, panic {
  val subscription = browser.watch_page(browser.EventTarget.Window, "offline").expect("watch page")
  val change = browser.next_observation(subscription)
  browser.unsubscribe(subscription).is_ok() && change is Ok(Page(event)) && event.name == "offline"
}

public fun history_test() -> Bool can browser.replace_state, browser.history_state, browser.page_state {
  browser.replace_state("/", [0, 255]).is_ok() && browser.history_state() == Ok(Some([0, 255])) &&
    browser.page_state() is Ok(state) && state.pixel_ratio > 0.0
}

public fun denied_service() -> Bool can browser.register_service {
  browser.register_service("compute") is Err(Denied)
}

public fun offline_test() -> Bool can browser.CacheStorage, browser.register_service, browser.unregister_service, panic {
  val registration = browser.register_service("offline").expect("register")
  if !browser.unregister_service(registration).expect("unregister") { return false }
  browser.cache_put("assets", "/offline/doc", "text/plain", [65, 66]).expect("cache")
  browser.cache_match("assets", "/offline/doc", 1) is Err(TooLarge) &&
    browser.cache_match("assets", "/offline/doc", 2) == Ok(Some([65, 66])) &&
    browser.cache_remove("assets", "/offline/doc") == Ok(true) &&
    browser.cache_match("assets", "/offline/doc", 2) == Ok(None) && browser.delete_cache("assets") == Ok(true)
}

public fun offscreen_test() -> Bool can browser.offscreen, browser.draw_offscreen, browser.snapshot, browser.close_offscreen,
  browser.close_bitmap, browser.draw, browser.canvas_pixels, browser.path_contains, browser.hydrate, browser.unmount, panic {
  val id = browser.NodeId(1)
  browser.hydrate([browser.Binding(id, path: [0], expected: "canvas")]).expect("canvas")
  val target = browser.offscreen(4, 4).expect("offscreen")
  val path = "M0 0H4V4H0Z"
  val commands = [
    canvas.Command.FillStyle(canvas.Paint.Solid("red")),
    canvas.Command.FillPath(path: copy(path), rule: canvas.FillRule.NonZero),
  ]
  browser.draw_offscreen(target, commands).expect("path")
  val image = browser.snapshot(target).expect("bitmap")
  browser.draw(id, [canvas.Command.Bitmap(image, destination: browser.Rect(x: 0.0, y: 0.0, width: 4.0, height: 4.0))]).expect("paint")
  val pixel = browser.canvas_pixels(id, canvas.Region(x: 1, y: 1, width: 1, height: 1))
  val hit = browser.path_contains(id, path, 1.0, 1.0)
  browser.close_bitmap(image).is_ok() && browser.close_offscreen(target).is_ok() &&
    browser.unmount().is_ok() && pixel == Ok([255, 0, 0, 255]) && hit == Ok(true)
}

public fun gpu_test(shader: String) -> Bool can browser.request_gpu, browser.compute_gpu, browser.close_gpu {
  match browser.request_gpu() {
    Err(Unsupported) | Err(Unavailable) => true
    Err(_) => false
    Ok(device) => {
      val bytes = browser.compute_gpu(device, shader, input: [3, 0, 0, 0], groups: 1)
      browser.close_gpu(device).is_ok() && bytes == Ok([6, 0, 0, 0])
    }
  }
}

public fun peer_test() -> Bool can browser.open_peer, browser.data_channel, browser.close_peer, browser.close_port, panic {
  val peer = browser.open_peer([]).expect("peer")
  val port = browser.data_channel(peer, "binary", 3).expect("data channel")
  browser.close_peer(peer).is_ok() && browser.data_channel(peer, "closed", 4) is Err(Closed) && browser.close_port(port).is_ok()
}

public fun animation_test() -> Bool can browser.animate, browser.animation_time, browser.control_animation, browser.animation_finished,
  browser.release_animation, browser.font_available, browser.fonts_ready, browser.hydrate, browser.unmount, panic {
  val id = browser.NodeId(8)
  browser.hydrate([browser.Binding(id, path: [0], expected: "div")]).expect("animation root")
  val frames = [
    browser.Keyframe(offset: 0.0, styles: [browser.KeyStyle(property: "opacity", value: "0")], easing: "linear"),
    browser.Keyframe(offset: 1.0, styles: [browser.KeyStyle(property: "opacity", value: "1")], easing: "linear"),
  ]
  val timing = browser.Timing(duration_ms: 500.0, delay_ms: 0.0, iterations: 1.0, fill: browser.FillMode.Both,
    direction: browser.Direction.Normal, easing: "linear")
  val animation = browser.animate(id, frames, timing).expect("keyframes")
  browser.control_animation(animation, browser.PlaybackCommand.Finish).expect("finish")
  browser.animation_finished(animation).expect("finished")
  browser.animation_time(animation) == Ok(Some(500.0)) && browser.unmount().is_ok() &&
    browser.animation_time(animation) is Err(Closed) && browser.fonts_ready().is_ok() &&
    browser.font_available("12px sans-serif", "abc") == Ok(true)
}

public fun identity_test() -> Bool can browser.permission, browser.generate_key, browser.release_key,
  browser.seal, browser.unseal, browser.digest, panic {
  val key = browser.generate_key().expect("generate key")
  val sealed = browser.seal(key, [1, 2, 3], [4]).expect("seal")
  val message = browser.unseal(key, sealed, [4])
  val digest = browser.digest(browser.Digest.Sha256, []).expect("digest")
  browser.release_key(key).is_ok() && browser.seal(key, [], []) is Err(Closed) &&
    message == Ok([1, 2, 3]) && digest.length() == 32 && browser.permission(browser.Permission.Geolocation).is_ok()
}

public fun source_test() -> Bool can browser.event_source, browser.next_source, browser.close_source, panic {
  val source = browser.event_source("/source", ["status"], false).expect("subscribe")
  val connected = browser.next_source(source)
  val message = browser.next_source(source)
  browser.close_source(source).is_ok() && connected == Ok(browser.SourceEvent.Connected) &&
    message == Ok(browser.SourceEvent.Data(name: "status", data: "ready", last_id: "3"))
}

public fun upload_test() -> Bool can browser.Blobs, browser.upload, browser.read_into, browser.close_body, panic {
  val file = browser.blob_from_bytes([1, 2, 3], "application/octet-stream").expect("payload")
  val body = browser.open_blob(file).expect("open")
  val response = browser.upload(body, browser.UploadMethod.Post, "/upload", "application/octet-stream", 5000).expect("upload")
  var bytes: List[UInt8] = []
  val count = browser.read_into(response.body, ref bytes, 3)
  browser.close_body(response.body).is_ok() && browser.close_blob(file).is_ok() && count == Ok(3) && bytes == [1, 2, 3]
}

public fun intl_test() -> Bool can browser.format_number, browser.collate, browser.plural, browser.segment,
  browser.format_datetime, browser.format_relative, browser.languages {
  browser.collate("en", "item2", "item10", browser.Sensitivity.Base, true) == Ok(browser.Comparison.Before) &&
    browser.plural("en", 1.0, false) == Ok(browser.Plural.One) &&
    browser.format_number("en-US", 0.5, browser.NumberStyle.Percent) == Ok("50%") &&
    browser.format_datetime("en-US", 0.0, "UTC", browser.DateStyle.Short, browser.DateStyle.Omit).is_ok() &&
    browser.format_relative("en", -1.0, browser.TimeUnit.Day).is_ok() && browser.languages().is_ok() &&
    browser.segment("en", "é🙂", browser.Granularity.Grapheme, 2) ==
      Ok([browser.Segment(start: 0, end: 2, word: false), browser.Segment(start: 2, end: 6, word: false)])
}

public fun device_test() -> Bool can browser.position, browser.gamepads, browser.share, browser.keep_awake, browser.release_wake, panic {
  val place = browser.position(false, 1000).expect("position")
  val lock = browser.keep_awake().expect("wake lock")
  browser.release_wake(lock).is_ok() && place.latitude == 1.5 && place.altitude == None &&
    browser.gamepads() is Ok(_) && browser.share("test", "text", "") is Err(Cancelled)
}

public fun timing_test() -> Bool can browser.UserTiming, browser.observe_performance, browser.timing_entries,
  browser.next_observation, browser.unsubscribe, panic {
  val watch = browser.observe_performance(browser.EntryKind.Measure, false).expect("observe measures")
  browser.mark("strat-start").expect("start")
  browser.mark("strat-end").expect("end")
  val duration = browser.measure_between("strat-span", "strat-start", "strat-end").expect("elapsed")
  val event = browser.next_observation(watch)
  browser.unsubscribe(watch).expect("unsubscribe")
  browser.clear_timing(browser.EntryKind.Mark, "strat-start").expect("clear start")
  browser.clear_timing(browser.EntryKind.Mark, "strat-end").expect("clear end")
  browser.clear_timing(browser.EntryKind.Measure, "strat-span").expect("clear measure")
  browser.performance_now().is_ok() && duration >= 0.0 && event is Ok(Performance(entries)) &&
    entries.first() is Some(entry) && entry.name == "strat-span" && entry.duration_ms == duration &&
    browser.timing_entries(browser.EntryKind.Resource, 128) is Ok(resources) && !resources.is_empty()
}

public fun peer_settings() -> Bool
  can browser.configured_peer, browser.configure_peer, browser.peer_configuration, browser.close_peer,
    browser.add_transceiver, browser.sender_encodings, browser.set_sender_encodings, browser.sender_stats,
    browser.replace_track, browser.set_sender_streams, browser.rtp_extensions, browser.set_rtp_extensions,
    browser.sender_capabilities, browser.sctp_info, browser.sender_transport_state, browser.sender_tones, panic
{
  val config = browser.PeerConfiguration(servers: [], ice: browser.IcePolicy.Relay, bundle: browser.BundlePolicy.MaxBundle, pool_size: 0)
  val peer = browser.configured_peer(config).expect("configured peer")
  if browser.peer_configuration(peer) != Ok(config) { return false }
  val all = move config with (ice: browser.IcePolicy.All)
  browser.configure_peer(peer, all).expect("update ICE policy")
  if browser.peer_configuration(peer) != Ok(all) { return false }
  val index = browser.add_transceiver(peer, browser.TrackKind.Video, browser.TrackDirection.SendOnly).expect("sender")
  if !(browser.set_sender_encodings(peer, index, []) is Err(Invalid)) { return false }
  val encodings = browser.sender_encodings(peer, index).expect("encoding parameters")
  val Some(first) = encodings.first() else { return false }
  if !(browser.sender_capabilities(browser.TrackKind.Video) is Ok(Some(caps)) && !caps.codecs.is_empty()) { return false }
  if !(browser.sctp_info(peer) is Ok(None)) { return false }
  if !(browser.sender_transport_state(peer, index) is Ok(None)) { return false }
  if !(browser.sender_tones(peer, index) is Ok(None)) { return false }
  val muted = copy(first) with (active: false, priority: Some(browser.RtpPriority.Low))
  browser.set_sender_encodings(peer, index, [move muted]).expect("disable sender")
  val result = browser.sender_encodings(peer, index).expect("muted encoding")
  browser.replace_track(peer, index, None).expect("detach track")
  val streams = browser.set_sender_streams(peer, index, [])
  if !(streams is Ok(_) || streams is Err(Unsupported)) { return false }
  if browser.rtp_extensions(peer, index, false) is Ok(extensions) {
    browser.set_rtp_extensions(peer, index, extensions).expect("preserve extensions")
  }
  val stats = browser.sender_stats(peer, index)
  browser.close_peer(peer).expect("close configured peer")
  result.first() is Some(encoding) && !encoding.active && stats.is_ok()
}

public fun transport_options() -> Bool
  can browser.connect_transport, browser.create_send_group, browser.open_sender, browser.open_stream,
    browser.stream_limits, browser.set_stream_limits, browser.transport_headers, browser.send_group_stats,
    browser.release_send_group, browser.close_transport, browser.reliable_only_supported, panic
{
  val limits = browser.IncomingLimits(unidirectional: Some(2), bidirectional: None)
  val options = browser.TransportOptions.new() with (incoming: limits, protocols: ["notes"],
    headers: [http.Header(name: "x-tag", value: "note")], require_unreliable: true, congestion: browser.CongestionControl.LowLatency)
  val session = browser.connect_transport("https://example.org/session", options).expect("session")
  if browser.reliable_only_supported() != Ok(false) || browser.stream_limits(session) != Ok(limits) { return false }
  val updated = limits with (bidirectional: Some(4))
  browser.set_stream_limits(session, updated).expect("update stream limits")
  if browser.stream_limits(session) != Ok(updated) { return false }
  if browser.transport_headers(session) != Ok(Some([http.Header(name: "x-session", value: "ready")])) { return false }
  val group = browser.create_send_group(session).expect("send group")
  val send = browser.SendOptions(group: Some(group), order: -7, wait_until_available: true)
  val _ = browser.open_sender(session, send).expect("unidirectional stream")
  val _ = browser.open_stream(session, send).expect("bidirectional stream")
  val stats = browser.send_group_stats(group)
  browser.release_send_group(group).expect("release group")
  val released = browser.open_sender(session, send) is Err(Closed)
  val remaining = browser.create_send_group(session).expect("second group")
  browser.close_transport(session).expect("close transport")
  stats == Ok(browser.SendStats(written: 3, sent: 2, acknowledged: 1)) && released &&
    browser.send_group_stats(remaining) is Err(Closed)
}

public fun transport_test() -> Bool can browser.open_transport, browser.accept_stream, browser.accept_body,
  browser.create_sender, browser.write_from, browser.finish, browser.read_into, browser.close_body,
  browser.send_datagram, browser.receive_datagram, browser.end_transport, browser.transport_closed,
  browser.close_transport, panic {
  val session = browser.open_transport("https://example.org/session").expect("transport")
  val Some(pair) = browser.accept_stream(session).expect("incoming pair") else { return false }
  val Some(body) = browser.accept_body(session).expect("incoming bytes") else { return false }
  val sink = browser.create_sender(session).expect("sender")
  var bytes: List[UInt8] = []
  if browser.read_into(body, ref bytes, 8) != Ok(1) || bytes != [7] { return false }
  browser.close_body(body).expect("close reader")
  if browser.write_from(sink, [8]) != Ok(1) { return false }
  browser.finish(sink).expect("finish sender")
  if !(browser.send_datagram(session, [1, 2, 3]) is Err(TooLarge)) { return false }
  browser.send_datagram(session, [1, 2]).expect("datagram")
  if browser.receive_datagram(session) != Ok(Some([])) || browser.receive_datagram(session) != Ok(Some([9])) { return false }
  val reason = browser.TransportClose(code: 12, reason: "done")
  browser.end_transport(session, reason).expect("end session")
  browser.transport_closed(session) == Ok(reason) && browser.read_into(pair.body, ref bytes, 1) is Err(Closed) &&
    browser.write_from(pair.destination, [0]) is Err(Closed) && browser.close_transport(session).is_ok()
}

public fun offline_samples() -> Bool can browser.offline_audio, browser.audio_command, browser.automate,
  browser.render_audio, browser.audio_samples, browser.close_audio, panic {
  val context = browser.offline_audio(1, 64, 8000.0).expect("offline context")
  val node = browser.AudioNode(1)
  browser.audio_command(context, browser.AudioCommand.Constant(node)).expect("constant")
  val curve = browser.Automation.Curve(values: [0.0, 1.0], time: 0.0, duration: 0.004)
  browser.automate(context, node, browser.AudioParameter.Offset, curve).expect("curve")
  browser.audio_command(context, browser.AudioCommand.Connect(source: node, destination: browser.speakers)).expect("route")
  browser.audio_command(context, browser.AudioCommand.Start(node, time: 0.0)).expect("start")
  browser.render_audio(context, 1).expect("render")
  val samples = browser.audio_samples(context, 1, 0, 0, 64).expect("read samples")
  browser.close_audio(context).is_ok() && samples.length() == 64 && samples[0] == 0.0 &&
    samples[16] > 0.49 && samples[16] < 0.51 && samples[48] == 1.0
}

public fun codec_test() -> Bool can browser.codec_supported, browser.open_codec, browser.offscreen, browser.draw_offscreen,
  browser.snapshot, browser.video_frame, browser.submit_frame, browser.submit_packet, browser.flush_codec,
  browser.next_codec, browser.close_codec, browser.reset_codec, browser.codec_info, browser.close_frame, browser.video_info,
  browser.close_bitmap, browser.close_offscreen, panic {
  val config = browser.CodecConfig.VideoEncoder(codec: "vp8", width: 16, height: 16, bitrate: 100000, frame_rate: 30.0)
  if browser.codec_supported(config) != Ok(true) { return false }
  val encoder = browser.open_codec(config, false).expect("encoder")
  val decoder = browser.open_codec(browser.CodecConfig.VideoDecoder(codec: "vp8", description: []), false).expect("decoder")
  val canvas_id = browser.offscreen(16, 16).expect("canvas")
  browser.draw_offscreen(canvas_id, [canvas.Command.BeginPath]).expect("draw")
  val image = browser.snapshot(canvas_id).expect("snapshot")
  for timestamp in [0.0, 1000.0] {
    val frame = browser.video_frame(image, timestamp, None).expect("frame")
    browser.submit_frame(encoder, frame, true).expect("encode")
    browser.close_frame(frame).expect("release")
  }
  browser.flush_codec(encoder).expect("flush encoder")
  for _ in 0..2 {
    val Ok(Encoded(packet)) = browser.next_codec(encoder) else { return false }
    browser.submit_packet(decoder, packet).expect("decode")
  }
  browser.flush_codec(decoder).expect("flush decoder")
  for timestamp in [0.0, 1000.0] {
    val Ok(Decoded(frame)) = browser.next_codec(decoder) else { return false }
    val info = browser.video_info(frame).expect("metadata")
    if info.timestamp_us != timestamp || info.width != 16 { return false }
    browser.close_frame(frame).expect("close frame")
  }
  browser.reset_codec(encoder).expect("reset")
  val info = browser.codec_info(encoder).expect("encoder info")
  browser.close_codec(encoder).is_ok() && browser.close_codec(decoder).is_ok() &&
    browser.close_bitmap(image).is_ok() && browser.close_offscreen(canvas_id).is_ok() && info.state == "unconfigured"
}

public fun negotiate() -> Bool can browser.open_peer, browser.close_peer, browser.add_transceiver, browser.transceivers,
  browser.peer_state, browser.peer_description, browser.begin_description, browser.remote_description,
  browser.peer_stats, browser.poll_peer, browser.create_channel, browser.channel_info, browser.sctp_info, panic {
  val left = browser.open_peer([]).expect("left")
  val right = browser.open_peer([]).expect("right")
  val _ = browser.poll_peer(left)
  val index = browser.add_transceiver(left, browser.TrackKind.Audio, browser.TrackDirection.ReceiveOnly).expect("audio")
  val options = browser.ChannelOptions(protocol: "bytes", ordered: true, max_lifetime: None, max_retransmits: None)
  val port = browser.create_channel(left, "local", options).expect("local channel")
  val info = browser.channel_info(port).expect("channel info")
  val offer = browser.begin_description(left, browser.DescriptionKind.Offer).expect("local offer")
  browser.remote_description(right, browser.DescriptionKind.Offer, offer).expect("remote offer")
  val answer = browser.begin_description(right, browser.DescriptionKind.Answer).expect("local answer")
  browser.remote_description(left, browser.DescriptionKind.Answer, answer).expect("remote answer")
  if !(browser.sctp_info(left) is Ok(Some(sctp)) && !sctp.state.is_empty()) { return false }
  val state = browser.peer_state(left).expect("state")
  val tracks = browser.transceivers(left).expect("transceivers")
  val stats = browser.peer_stats(left).expect("stats")
  val description = browser.peer_description(right, browser.DescriptionSlot.CurrentRemote).expect("sdp")
  browser.close_peer(left).is_ok() && browser.close_peer(right).is_ok() && state.signaling == "stable" &&
    info.label == "local" && tracks.first() is Some(track) && track.index == index &&
    !stats.is_empty() && description is Some(value) && value.kind == "offer"
}

public fun buffers_test() -> Bool can browser.hydrate, browser.render_gl, browser.gl_query, browser.unmount, panic {
  val id = browser.NodeId(1)
  val version = webgl.Version.WebGL2
  browser.hydrate([browser.Binding(id, path: [0], expected: "canvas")]).expect("canvas")
  val buffer = webgl.Buffer(8)
  val target: UInt32 = 34962
  val batch = [
    webgl.Command.Apply(webgl.Action.CreateBuffer(id: buffer)),
    webgl.Command.Apply(webgl.Action.BindBuffer(target, value: Some(buffer))),
    webgl.Command.Apply(webgl.Action.Allocate(target, size: 4, usage: 35044)),
    webgl.Command.Apply(webgl.Action.BufferSubData(target, offset: 1, data: [42, 1])),
  ]
  if browser.render_gl(id, version, batch) != Ok(webgl.Status.Complete) { return false }
  if browser.gl_query(id, version, webgl.Inspection.Constant("FLOAT_MAT2x3")) != Ok(webgl.Value.Number(35685)) { return false }
  val read = browser.gl_query(id, version, webgl.Inspection.GetBufferSubData(target, offset: 0, size: 4))
  if browser.render_gl(id, version, [webgl.Command.DeleteBuffer(buffer)]) != Ok(webgl.Status.Complete) { return false }
  val exists = browser.gl_query(id, version, webgl.Inspection.IsBuffer(buffer))
  browser.unmount().is_ok() && read == Ok(webgl.Value.Bytes([0, 42, 1, 0])) && exists == Ok(webgl.Value.Boolean(false))
}

public fun gpu_bundles(code: String) -> Bool can browser.request_gpu, browser.gpu_submit, browser.gpu_read,
  browser.watch_gpu_errors, browser.unsubscribe, browser.close_gpu, panic {
  val Ok(device) = browser.request_gpu() else { return false }
  val errors = browser.watch_gpu_errors(device).expect("GPU errors")
  val shader = webgpu.Shader(1)
  val pipeline = webgpu.Pipeline(1)
  val texture = webgpu.Texture(1)
  val queries = webgpu.QuerySet(1)
  val bundle = webgpu.RenderBundle(1)
  val buffer = webgpu.Buffer(1)
  val commands = [
    webgpu.Command.Buffer(id: buffer, size: 8, usage: 516),
    webgpu.Command.Texture(id: texture, width: 4, height: 4, format: "rgba8unorm", usage: 16),
    webgpu.Command.Shader(id: shader, code: copy(code)),
    webgpu.Command.Render(id: pipeline, shader, vertex: "vertex", fragment: "fragment", format: "rgba8unorm",
      topology: "triangle-list", layouts: [], layout: None),
    webgpu.Command.QuerySet(id: queries, kind: webgpu.QueryType.Occlusion, count: 1),
    webgpu.Command.RenderBundle(id: bundle, format: "rgba8unorm", draws: [
      webgpu.Draw(pipeline, groups: [], buffers: [], vertices: 3, instances: 1),
    ]),
    webgpu.Command.ExecuteBundles(target: webgpu.Target.Texture(texture), bundles: [bundle],
      occlusion: Some(webgpu.Query(set: queries, index: 0)), timestamps: None),
    webgpu.Command.ResolveQueries(set: queries, first: 0, count: 1, buffer, offset: 0),
    webgpu.Command.Release(webgpu.Resource.RenderBundle(bundle)),
    webgpu.Command.Release(webgpu.Resource.QuerySet(queries)),
  ]
  val status = browser.gpu_submit(device, commands)
  val bytes = browser.gpu_read(device, buffer, 0, 8)
  browser.unsubscribe(errors).is_ok() && browser.close_gpu(device).is_ok() &&
    status == Ok(webgpu.Status.Complete) && bytes is Ok(data) && data.length() == 8 && data != [0, 0, 0, 0, 0, 0, 0, 0]
}

public fun frame_properties() -> Bool can browser.offscreen, browser.draw_offscreen, browser.snapshot,
  browser.video_frame, browser.video_metadata, browser.video_info, browser.close_frame, browser.close_offscreen,
  browser.close_bitmap, panic {
  val id = browser.offscreen(8, 8).expect("canvas")
  browser.draw_offscreen(id, [canvas.Command.BeginPath]).expect("context")
  val image = browser.snapshot(id).expect("image")
  val frame = browser.video_frame(image, 1000, None).expect("video frame")
  val color = browser.video_info(frame).expect("frame properties").color_space
  val metadata = browser.video_metadata(frame)
  browser.close_frame(frame).expect("frame release")
  browser.close_bitmap(image).expect("image release")
  browser.close_offscreen(id).expect("canvas release")
  color.primaries == Some("bt709") && color.full_range == Some(true) &&
    (metadata is Err(Unsupported) || (metadata is Ok(info) && info.properties == "{}" && info.segmentation_mask == None))
}

public fun gpu_buffers(code: String) -> Bool can browser.request_gpu, browser.gpu_submit, browser.gpu_label,
  browser.gpu_read, browser.gpu_sync, browser.close_gpu, panic {
  val Ok(device) = browser.request_gpu() else { return false }
  val id = webgpu.Buffer(1)
  val shader = webgpu.Shader(1)
  val pipeline = webgpu.Pipeline(1)
  val group = webgpu.Group(1)
  val resource = webgpu.Resource.Buffer(id)
  val commands = [
    webgpu.Command.Buffer(id, size: 4, usage: 140),
    webgpu.Command.Label(resource, label: "counter"),
    webgpu.Command.Write(buffer: id, offset: 0, bytes: [7, 0, 0, 0]),
    webgpu.Command.Shader(id: shader, code: copy(code)),
    webgpu.Command.Compute(id: pipeline, shader, entry: "main", layout: None),
    webgpu.Command.Bind(id: group, pipeline, index: 0, entries: [webgpu.Binding.Buffer(binding: 0, buffer: id, offset: 0, size: 4)]),
    webgpu.Command.Dispatch(pipeline, groups: [webgpu.Slot(index: 0, group)], x: 1, y: 1, z: 1),
  ]
  if browser.gpu_submit(device, commands) != Ok(webgpu.Status.Complete) { return false }
  browser.gpu_sync(device).expect("work done")
  val bytes = browser.gpu_read(device, id, 0, 4)
  val label = browser.gpu_label(device, resource)
  val released = browser.gpu_submit(device, [webgpu.Command.Release(resource)])
  browser.close_gpu(device).is_ok() && bytes == Ok([14, 0, 0, 0]) && label == Ok("counter") && released == Ok(webgpu.Status.Complete)
}

public fun usb_test() -> Bool can browser.usb_devices, browser.usb_descriptor, browser.open_usb, browser.configure_usb,
  browser.claim_usb, browser.alternate_usb, browser.control_in, browser.control_out, browser.transfer_in,
  browser.transfer_out, browser.isochronous_in, browser.isochronous_out, browser.clear_usb_halt,
  browser.release_usb, browser.close_usb, browser.close_device, panic {
  val devices = browser.usb_devices().expect("devices")
  val Some(device) = devices.first() else { return false }
  browser.open_usb(device).expect("open")
  browser.configure_usb(device, 1).expect("configure")
  browser.claim_usb(device, 2).expect("claim")
  browser.alternate_usb(device, 2, 3).expect("alternate")
  val info = browser.usb_descriptor(device).expect("descriptor")
  if info.vendor != 4660 || info.configuration != Some(1) || info.serial != None { return false }
  val setup = usb.Setup(request_type: usb.RequestType.Vendor, recipient: usb.Recipient.Interface, request: 7, value: 1, index: 2)
  val incoming = browser.control_in(device, setup, 2).expect("control input")
  if incoming.data != Some([4, 5]) || incoming.status != usb.Status.Ok { return false }
  if !(browser.control_out(device, setup, [42]) is Ok(sent) && sent.written == 1) { return false }
  if !(browser.transfer_in(device, 3, 8) is Ok(stalled) && stalled.status == usb.Status.Stall && stalled.data == None) { return false }
  browser.clear_usb_halt(device, usb.Direction.In, 3).expect("halt")
  if !(browser.transfer_out(device, 3, [7]) is Ok(sent) && sent.written == 1) { return false }
  val input = browser.isochronous_in(device, 1, [2, 1]).expect("packets")
  val output = browser.isochronous_out(device, 1, [1, 2, 3], [2, 1]).expect("output")
  if input.data != Some([4, 5]) || input.packets.length() != 2 || input.packets[1].status != usb.Status.Babble { return false }
  if output.length() != 2 || output[0].written != 2 || output[1].status != usb.Status.Stall { return false }
  if !(browser.isochronous_out(device, 1, [1], [2]) is Err(Invalid)) { return false }
  browser.release_usb(device, 2).is_ok() && browser.close_usb(device).is_ok() && browser.close_device(device).is_ok()
}
`
export const featureExports = ['listener_graph', 'stats_test', 'gpu_bundles', 'frame_properties', 'media_sources', 'midi_test', 'frame_exchange', 'popup_exchange', 'listen_parent', 'receive_ready', 'usb_test', 'gpu_buffers', 'buffers_test', 'negotiate', 'codec_test', 'offline_samples', 'peer_settings', 'transport_options', 'transport_test', 'timing_test', 'device_test', 'intl_test', 'source_test', 'upload_test', 'identity_test', 'animation_test', 'peer_test', 'offscreen_test', 'gpu_test', 'denied_service', 'offline_test', 'form_test', 'watch', 'history_test', 'edit_test', 'detach', 'audio_test', 'transfer_bytes', 'worker_entry', 'worker_test', 'channel_test', 'locked']
