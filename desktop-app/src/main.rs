//! Mexo Browser — windowed desktop app.
//!
//! Created by Mexo — Developer: https://t.me/mexopro
//!
//! This is a native egui window (no WebView). On launch it spawns the
//! sibling engine binary (`mexo-browser[.exe] serve`) on a free localhost
//! port, connects to it over the Chrome DevTools Protocol, shows the
//! engine's screencast frames, and forwards mouse / scroll / keyboard
//! input — the same logic as the Android shell in `../android-app/`.
//! The engine (Obscura-based, Apache-2.0) does all page rendering.
//! The engine process is killed when this window closes.

#![cfg_attr(windows, windows_subsystem = "windows")]

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use base64::Engine as _;
use eframe::egui;
use serde_json::{json, Value};

// ---------------------------------------------------------------- CDP client

/// Minimal CDP client over a raw WebSocket (loopback only), mirroring
/// android-app's CdpClient.kt. No external websocket dependency.
struct Cdp {
    writer: Arc<Mutex<TcpStream>>,
    next_id: AtomicU64,
    pending: Arc<Mutex<HashMap<u64, Sender<Value>>>>,
    open: Arc<AtomicBool>,
}

enum CdpEvent {
    Frame { jpeg: Vec<u8>, ack_session: i64 },
    Navigated(String),
    Loaded,
    Status(String),
    Ready,
    Closed(String),
}

impl Cdp {
    fn connect(ws_url: &str, events: Sender<CdpEvent>) -> Result<Arc<Cdp>, String> {
        // ws://127.0.0.1:PORT/path
        let rest = ws_url.strip_prefix("ws://").ok_or("bad ws url")?;
        let (hostport, path) = match rest.find('/') {
            Some(i) => (&rest[..i], &rest[i..]),
            None => (rest, "/"),
        };
        let mut stream = TcpStream::connect(hostport).map_err(|e| e.to_string())?;
        stream.set_nodelay(true).ok();
        let key = base64::engine::general_purpose::STANDARD
            .encode([0x4d, 0x65, 0x78, 0x6f, 0x42, 0x72, 0x6f, 0x77, 0x73, 0x65, 0x72, 0x21, 0x01, 0x02, 0x03, 0x04]);
        let handshake = format!(
            "GET {path} HTTP/1.1\r\nHost: {hostport}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        );
        stream.write_all(handshake.as_bytes()).map_err(|e| e.to_string())?;
        let mut reader = BufReader::new(stream.try_clone().map_err(|e| e.to_string())?);
        let mut status = String::new();
        reader.read_line(&mut status).map_err(|e| e.to_string())?;
        if !status.contains("101") {
            return Err(format!("websocket handshake failed: {}", status.trim()));
        }
        loop {
            let mut line = String::new();
            let n = reader.read_line(&mut line).map_err(|e| e.to_string())?;
            if n == 0 || line == "\r\n" {
                break;
            }
        }

        let cdp = Arc::new(Cdp {
            writer: Arc::new(Mutex::new(stream)),
            next_id: AtomicU64::new(1),
            pending: Arc::new(Mutex::new(HashMap::new())),
            open: Arc::new(AtomicBool::new(true)),
        });

        let reader_cdp = cdp.clone();
        std::thread::spawn(move || {
            let mut fragments: Vec<u8> = Vec::new();
            loop {
                let mut head = [0u8; 2];
                if reader.read_exact(&mut head).is_err() {
                    break;
                }
                let fin = head[0] & 0x80 != 0;
                let opcode = head[0] & 0x0f;
                let masked = head[1] & 0x80 != 0;
                let mut len = (head[1] & 0x7f) as u64;
                if len == 126 {
                    let mut b = [0u8; 2];
                    if reader.read_exact(&mut b).is_err() { break; }
                    len = u16::from_be_bytes(b) as u64;
                } else if len == 127 {
                    let mut b = [0u8; 8];
                    if reader.read_exact(&mut b).is_err() { break; }
                    len = u64::from_be_bytes(b);
                }
                let mut mask = [0u8; 4];
                if masked && reader.read_exact(&mut mask).is_err() {
                    break;
                }
                let mut payload = vec![0u8; len as usize];
                if reader.read_exact(&mut payload).is_err() {
                    break;
                }
                if masked {
                    for i in 0..payload.len() {
                        payload[i] ^= mask[i % 4];
                    }
                }
                match opcode {
                    0x8 => break,
                    0x9 => reader_cdp.send_frame(0x8a, &payload),
                    0x1 | 0x2 | 0x0 => {
                        fragments.extend_from_slice(&payload);
                        if fin {
                            let text = String::from_utf8_lossy(&fragments).into_owned();
                            fragments.clear();
                            reader_cdp.dispatch(&text, &events);
                        }
                    }
                    _ => {}
                }
            }
            reader_cdp.open.store(false, Ordering::SeqCst);
            let _ = events.send(CdpEvent::Closed("engine connection closed".into()));
        });
        Ok(cdp)
    }

    fn dispatch(&self, text: &str, events: &Sender<CdpEvent>) {
        let Ok(msg) = serde_json::from_str::<Value>(text) else { return };
        if let Some(id) = msg.get("id").and_then(Value::as_u64) {
            if let Some(tx) = self.pending.lock().unwrap().remove(&id) {
                let _ = tx.send(msg);
            }
            return;
        }
        let method = msg.get("method").and_then(Value::as_str).unwrap_or("");
        let params = msg.get("params").cloned().unwrap_or(Value::Null);
        match method {
            "Page.screencastFrame" => {
                let ack = params.get("sessionId").and_then(Value::as_i64).unwrap_or(-1);
                if let Some(data) = params.get("data").and_then(Value::as_str) {
                    if let Ok(jpeg) = base64::engine::general_purpose::STANDARD.decode(data) {
                        let _ = events.send(CdpEvent::Frame { jpeg, ack_session: ack });
                    }
                }
            }
            "Page.frameNavigated" => {
                if let Some(url) = params.pointer("/frame/url").and_then(Value::as_str) {
                    if !url.is_empty() && url != "about:blank" {
                        let _ = events.send(CdpEvent::Navigated(url.to_string()));
                    }
                }
            }
            "Page.loadEventFired" => {
                let _ = events.send(CdpEvent::Loaded);
            }
            _ => {}
        }
    }

    fn send_frame(&self, first_byte: u8, payload: &[u8]) {
        let mask = [0x3a, 0x7f, 0x11, 0x5c];
        let mut frame = Vec::with_capacity(payload.len() + 14);
        frame.push(first_byte);
        if payload.len() < 126 {
            frame.push(0x80 | payload.len() as u8);
        } else if payload.len() < 65536 {
            frame.push(0x80 | 126);
            frame.extend_from_slice(&(payload.len() as u16).to_be_bytes());
        } else {
            frame.push(0x80 | 127);
            frame.extend_from_slice(&(payload.len() as u64).to_be_bytes());
        }
        frame.extend_from_slice(&mask);
        frame.extend(payload.iter().enumerate().map(|(i, b)| b ^ mask[i % 4]));
        if let Ok(mut w) = self.writer.lock() {
            let _ = w.write_all(&frame);
            let _ = w.flush();
        }
    }

    fn send_msg(&self, id: u64, method: &str, params: Value, session: Option<&str>) {
        let mut msg = json!({ "id": id, "method": method, "params": params });
        if let Some(s) = session {
            msg["sessionId"] = json!(s);
        }
        self.send_frame(0x81, msg.to_string().as_bytes());
    }

    /// Blocking call (background threads only).
    fn call(&self, method: &str, params: Value, session: Option<&str>) -> Result<Value, String> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = channel();
        self.pending.lock().unwrap().insert(id, tx);
        self.send_msg(id, method, params, session);
        let resp = rx
            .recv_timeout(Duration::from_secs(60))
            .map_err(|_| format!("timed out waiting for {method}"))?;
        if let Some(err) = resp.get("error") {
            return Err(format!("{method} failed: {}", err["message"].as_str().unwrap_or("?")));
        }
        Ok(resp.get("result").cloned().unwrap_or(Value::Null))
    }

    fn call_async(&self, method: &str, params: Value, session: Option<&str>) {
        if !self.open.load(Ordering::SeqCst) {
            return;
        }
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        self.send_msg(id, method, params, session);
    }
}

// ------------------------------------------------------------------- engine

fn engine_path() -> PathBuf {
    if let Ok(p) = std::env::var("MEXO_ENGINE") {
        return PathBuf::from(p);
    }
    let exe_name = if cfg!(windows) { "mexo-browser.exe" } else { "mexo-browser" };
    if let Ok(self_exe) = std::env::current_exe() {
        if let Some(dir) = self_exe.parent() {
            let sibling = dir.join(exe_name);
            if sibling.exists() {
                return sibling;
            }
            // Dev layout: desktop-app/target/release/MexoBrowser next to
            // repo target/release/mexo-browser.
            let dev = dir.join("../../../target/release").join(exe_name);
            if dev.exists() {
                return dev;
            }
        }
    }
    PathBuf::from(exe_name)
}

fn storage_dir() -> PathBuf {
    #[cfg(windows)]
    let base = std::env::var("LOCALAPPDATA").unwrap_or_else(|_| ".".into());
    #[cfg(not(windows))]
    let base = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    #[cfg(windows)]
    let dir = PathBuf::from(base).join("MexoBrowser").join("storage");
    #[cfg(not(windows))]
    let dir = PathBuf::from(base).join(".local/share/mexo-browser/storage");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

fn free_port() -> u16 {
    TcpListener::bind("127.0.0.1:0")
        .and_then(|l| l.local_addr())
        .map(|a| a.port())
        .unwrap_or(9222)
}

fn http_get(port: u16, path: &str) -> Result<String, String> {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).map_err(|e| e.to_string())?;
    stream.set_read_timeout(Some(Duration::from_secs(2))).ok();
    let req = format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    stream.write_all(req.as_bytes()).map_err(|e| e.to_string())?;
    let mut body = String::new();
    stream.read_to_string(&mut body).map_err(|e| e.to_string())?;
    let split = body.find("\r\n\r\n").ok_or("bad http response")?;
    Ok(body[split + 4..].to_string())
}

struct Engine {
    child: Child,
    cdp: Arc<Cdp>,
    session: String,
}

fn start_engine(
    events: Sender<CdpEvent>,
    start_url: String,
    viewport: (u32, u32),
) -> Result<Engine, String> {
    let engine = engine_path();
    if !engine.exists() && engine.components().count() > 1 {
        return Err(format!(
            "Engine not found at {}. Reinstall Mexo Browser, or set MEXO_ENGINE.",
            engine.display()
        ));
    }
    let port = free_port();
    let mut cmd = Command::new(&engine);
    cmd.args([
        "serve",
        "--port",
        &port.to_string(),
        "--host",
        "127.0.0.1",
        "--storage-dir",
        &storage_dir().to_string_lossy(),
    ])
    .stdout(Stdio::null())
    .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW: no console flash
    }
    let mut child = cmd
        .spawn()
        .map_err(|e| format!("could not start engine {}: {e}", engine.display()))?;

    // Wait for the CDP HTTP endpoint, like the Android shell does.
    let deadline = Instant::now() + Duration::from_secs(60);
    let ws_url = loop {
        if let Ok(body) = http_get(port, "/json/list") {
            if let Ok(list) = serde_json::from_str::<Value>(&body) {
                if let Some(ws) = list
                    .get(0)
                    .and_then(|t| t.get("webSocketDebuggerUrl"))
                    .and_then(Value::as_str)
                {
                    break ws.to_string();
                }
            }
        }
        if Instant::now() > deadline {
            let _ = child.kill();
            return Err("engine did not answer in 60 seconds".into());
        }
        std::thread::sleep(Duration::from_millis(300));
    };

    let cdp = Cdp::connect(&ws_url, events.clone())?;
    let target = cdp.call("Target.createTarget", json!({ "url": "about:blank" }), None)?;
    let target_id = target["targetId"].as_str().ok_or("no targetId")?;
    let attached = cdp.call(
        "Target.attachToTarget",
        json!({ "targetId": target_id, "flatten": true }),
        None,
    )?;
    let session = attached["sessionId"].as_str().ok_or("no sessionId")?.to_string();
    let s = Some(session.as_str());
    cdp.call("Page.enable", json!({}), s)?;
    set_viewport(&cdp, &session, viewport);
    start_screencast(&cdp, &session, viewport);
    let _ = events.send(CdpEvent::Ready);
    // A failed first navigation must not kill the app/engine: the user can
    // still type another address. Report it in the status line instead.
    if let Err(e) = cdp.call("Page.navigate", json!({ "url": normalize_url(&start_url) }), s) {
        let _ = events.send(CdpEvent::Status(format!("Could not load page: {e}")));
    }
    Ok(Engine { child, cdp, session })
}

fn set_viewport(cdp: &Cdp, session: &str, (w, h): (u32, u32)) {
    let _ = cdp.call(
        "Emulation.setDeviceMetricsOverride",
        json!({ "width": w, "height": h, "deviceScaleFactor": 1, "mobile": false }),
        Some(session),
    );
}

fn start_screencast(cdp: &Cdp, session: &str, (w, h): (u32, u32)) {
    let _ = cdp.call(
        "Page.startScreencast",
        json!({ "format": "jpeg", "quality": 80, "maxWidth": w, "maxHeight": h, "everyNthFrame": 1 }),
        Some(session),
    );
}

fn normalize_url(input: &str) -> String {
    let t = input.trim();
    if t.is_empty() {
        return "about:blank".into();
    }
    if t.starts_with("http://") || t.starts_with("https://") || t.starts_with("about:") || t.starts_with("data:") {
        t.to_string()
    } else if t.contains('.') && !t.contains(' ') {
        format!("https://{t}")
    } else {
        format!("https://duckduckgo.com/?q={}", url_encode(t))
    }
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

// ---------------------------------------------------------------------- app

struct App {
    address: String,
    status: String,
    events: Receiver<CdpEvent>,
    engine: Option<Arc<Mutex<Engine>>>,
    texture: Option<egui::TextureHandle>,
    frame_size: (u32, u32),
    viewport: (u32, u32),
    pending_resize: Option<((u32, u32), Instant)>,
    address_focused: bool,
    engine_slot: Option<Arc<Mutex<Option<Engine>>>>,
}

impl App {
    fn new(start_url: String) -> Self {
        let (tx, rx) = channel();
        let viewport = (1280, 800);
        let status = "Starting Mexo Browser engine…".to_string();
        let engine_slot: Arc<Mutex<Option<Engine>>> = Arc::new(Mutex::new(None));
        let shared = engine_slot.clone();
        let events_tx = tx.clone();
        let thread_url = start_url.clone();
        std::thread::spawn(move || match start_engine(events_tx.clone(), thread_url, viewport) {
            Ok(engine) => {
                *shared.lock().unwrap() = Some(engine);
            }
            Err(e) => {
                let _ = events_tx.send(CdpEvent::Status(format!("Engine failed to start: {e}")));
            }
        });
        // The UI thread needs the started engine; bridge via a watcher that
        // moves it into the App through an event-free shared slot. We keep a
        // second handle inside App by polling this slot in `ui`.
        App {
            address: start_url.clone(),
            status,
            events: rx,
            engine: None,
            texture: None,
            frame_size: (0, 0),
            viewport,
            pending_resize: None,
            address_focused: false,
            engine_slot: None,
        }
        .with_slot(engine_slot)
    }

    // Polling slot for the engine started on the background thread.
    fn with_slot(mut self, slot: Arc<Mutex<Option<Engine>>>) -> Self {
        self.engine_slot = Some(slot);
        self
    }

    fn cdp(&self) -> Option<(Arc<Cdp>, String)> {
        let engine = self.engine.as_ref()?;
        let guard = engine.lock().unwrap();
        Some((guard.cdp.clone(), guard.session.clone()))
    }

    fn navigate(&mut self, input: &str) {
        let url = normalize_url(input);
        self.address = url.clone();
        self.status = format!("Loading {url}");
        if let Some((cdp, session)) = self.cdp() {
            std::thread::spawn(move || {
                let _ = cdp.call("Page.navigate", json!({ "url": url }), Some(&session));
            });
        }
    }

    fn history_step(&self, delta: i64) {
        if let Some((cdp, session)) = self.cdp() {
            std::thread::spawn(move || {
                let s = Some(session.as_str());
                if let Ok(history) = cdp.call("Page.getNavigationHistory", json!({}), s) {
                    let current = history["currentIndex"].as_i64().unwrap_or(0);
                    if let Some(entries) = history["entries"].as_array() {
                        let next = current + delta;
                        if next >= 0 && (next as usize) < entries.len() {
                            let id = entries[next as usize]["id"].as_i64().unwrap_or(0);
                            let _ = cdp.call("Page.navigateToHistoryEntry", json!({ "entryId": id }), s);
                        }
                    }
                }
            });
        }
    }

    fn drain_events(&mut self, ctx: &egui::Context) {
        // Adopt the engine once the background thread has started it.
        if self.engine.is_none() {
            if let Some(slot) = &self.engine_slot {
                if let Some(engine) = slot.lock().unwrap().take() {
                    self.engine = Some(Arc::new(Mutex::new(engine)));
                }
            }
        }
        while let Ok(event) = self.events.try_recv() {
            match event {
                CdpEvent::Frame { jpeg, ack_session } => {
                    if ack_session >= 0 {
                        if let Some((cdp, session)) = self.cdp() {
                            cdp.call_async(
                                "Page.screencastFrameAck",
                                json!({ "sessionId": ack_session }),
                                Some(&session),
                            );
                        }
                    }
                    if let Ok(img) = image::load_from_memory_with_format(&jpeg, image::ImageFormat::Jpeg) {
                        let rgb = img.to_rgb8();
                        let (w, h) = (rgb.width(), rgb.height());
                        let color = egui::ColorImage::from_rgb([w as usize, h as usize], rgb.as_raw());
                        match &mut self.texture {
                            Some(tex) => tex.set(color, egui::TextureOptions::LINEAR),
                            None => {
                                self.texture =
                                    Some(ctx.load_texture("page", color, egui::TextureOptions::LINEAR))
                            }
                        }
                        self.frame_size = (w, h);
                    }
                }
                CdpEvent::Navigated(url) => {
                    if !self.address_focused {
                        self.address = url.clone();
                    }
                    self.status = url;
                }
                CdpEvent::Loaded => self.status = "Loaded".into(),
                CdpEvent::Ready => self.status = "Mexo Browser engine ready".into(),
                CdpEvent::Status(s) | CdpEvent::Closed(s) => self.status = s,
            }
        }
    }
}

// Field kept out of the struct literal above for readability.
impl App {
    fn apply_resize_if_due(&mut self) {
        if let Some((size, at)) = self.pending_resize {
            if at.elapsed() > Duration::from_millis(350) && size != self.viewport {
                self.viewport = size;
                self.pending_resize = None;
                if let Some((cdp, session)) = self.cdp() {
                    std::thread::spawn(move || {
                        set_viewport(&cdp, &session, size);
                        let _ = cdp.call("Page.stopScreencast", json!({}), Some(&session));
                        start_screencast(&cdp, &session, size);
                    });
                }
            }
        }
    }
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        self.drain_events(&ctx);
        self.apply_resize_if_due();
        ctx.request_repaint_after(Duration::from_millis(50));

        egui::CentralPanel::default().show(ui, |ui| {
            // Toolbar: back / forward / reload / address bar / Go
            ui.horizontal(|ui| {
                if ui.button("<").on_hover_text("Back").clicked() {
                    self.history_step(-1);
                }
                if ui.button(">").on_hover_text("Forward").clicked() {
                    self.history_step(1);
                }
                if ui.button("Reload").on_hover_text("Reload").clicked() {
                    if let Some((cdp, session)) = self.cdp() {
                        std::thread::spawn(move || {
                            let _ = cdp.call("Page.reload", json!({}), Some(&session));
                        });
                    }
                }
                let addr = ui.add(
                    egui::TextEdit::singleline(&mut self.address)
                        .hint_text("Search or type a web address")
                        .desired_width(ui.available_width() - 60.0),
                );
                self.address_focused = addr.has_focus();
                let go = ui.button("Go").clicked()
                    || (addr.lost_focus() && ui.input(|i| i.key_pressed(egui::Key::Enter)));
                if go {
                    let input = self.address.clone();
                    self.navigate(&input);
                }
            });
            ui.horizontal(|ui| {
                ui.label(&self.status);
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    ui.hyperlink_to("Created by Mexo", "https://t.me/mexopro");
                });
            });
            ui.separator();

            // Page area
            let avail = ui.available_size();
            let want = (
                (avail.x as u32).clamp(320, 2560),
                (avail.y as u32).clamp(240, 1600),
            );
            if want != self.viewport && self.pending_resize.map(|(s, _)| s) != Some(want) {
                self.pending_resize = Some((want, Instant::now()));
            }

            if let Some(tex) = &self.texture {
                let img = egui::Image::new((tex.id(), avail)).sense(egui::Sense::click_and_drag());
                let resp = ui.add(img);
                self.forward_input(ui, &resp, avail);
            } else {
                ui.centered_and_justified(|ui| {
                    ui.label("Mexo Browser is starting…\nIf this stays, the engine (mexo-browser) may be missing next to this app.");
                });
            }
        });
    }

    fn on_exit(&mut self, _gl: Option<&eframe::glow::Context>) {
        if let Some(engine) = &self.engine {
            if let Ok(mut guard) = engine.lock() {
                let _ = guard.child.kill();
                let _ = guard.child.wait();
            }
        }
    }
}

impl App {
    fn forward_input(&self, ui: &egui::Ui, resp: &egui::Response, avail: egui::Vec2) {
        let Some((cdp, session)) = self.cdp() else { return };
        let s = Some(session.as_str());
        let scale_x = self.viewport.0 as f32 / avail.x.max(1.0);
        let scale_y = self.viewport.1 as f32 / avail.y.max(1.0);
        let to_page = |pos: egui::Pos2| {
            (
                ((pos.x - resp.rect.min.x) * scale_x) as f64,
                ((pos.y - resp.rect.min.y) * scale_y) as f64,
            )
        };

        if resp.clicked() {
            if let Some(pos) = resp.interact_pointer_pos() {
                let (x, y) = to_page(pos);
                for kind in ["mousePressed", "mouseReleased"] {
                    cdp.call_async(
                        "Input.dispatchMouseEvent",
                        json!({ "type": kind, "x": x, "y": y, "button": "left", "clickCount": 1 }),
                        s,
                    );
                }
            }
        }
        if resp.hovered() {
            let scroll = ui.input(|i| i.smooth_scroll_delta);
            if scroll.y.abs() > 0.5 {
                if let Some(pos) = resp.hover_pos() {
                    let (x, y) = to_page(pos);
                    cdp.call_async(
                        "Input.dispatchMouseEvent",
                        json!({ "type": "mouseWheel", "x": x, "y": y,
                                "deltaX": -scroll.x as f64, "deltaY": -scroll.y as f64 }),
                        s,
                    );
                }
            }
        }
        // Keyboard typing goes to the page unless the address bar has focus.
        if !self.address_focused {
            let events = ui.input(|i| i.events.clone());
            for event in events {
                match event {
                    egui::Event::Text(text) => {
                        cdp.call_async("Input.insertText", json!({ "text": text }), s);
                    }
                    egui::Event::Key { key, pressed: true, .. } => {
                        let (name, code) = match key {
                            egui::Key::Backspace => ("Backspace", 8),
                            egui::Key::Enter => ("Enter", 13),
                            egui::Key::Tab => ("Tab", 9),
                            egui::Key::Escape => ("Escape", 27),
                            egui::Key::Delete => ("Delete", 46),
                            egui::Key::ArrowLeft => ("ArrowLeft", 37),
                            egui::Key::ArrowUp => ("ArrowUp", 38),
                            egui::Key::ArrowRight => ("ArrowRight", 39),
                            egui::Key::ArrowDown => ("ArrowDown", 40),
                            egui::Key::Home => ("Home", 36),
                            egui::Key::End => ("End", 35),
                            _ => continue,
                        };
                        for kind in ["keyDown", "keyUp"] {
                            cdp.call_async(
                                "Input.dispatchKeyEvent",
                                json!({ "type": kind, "key": name, "code": name,
                                        "windowsVirtualKeyCode": code }),
                                s,
                            );
                        }
                    }
                    _ => {}
                }
            }
        }
    }
}

fn main() -> eframe::Result {
    let start_url = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "https://duckduckgo.com".to_string());
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Mexo Browser")
            .with_inner_size([1280.0, 860.0])
            .with_min_inner_size([480.0, 360.0]),
        ..Default::default()
    };
    eframe::run_native(
        "Mexo Browser",
        options,
        Box::new(move |_cc| Ok(Box::new(App::new(start_url.clone())))),
    )
}
