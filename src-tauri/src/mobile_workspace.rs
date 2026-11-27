//! Optional, authenticated companion transport for the existing desktop command handlers.
mod chat;
use std::collections::{HashMap, VecDeque};
use std::net::{Ipv4Addr, SocketAddrV4};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use axum::{
    body::{Body, Bytes},
    extract::{DefaultBodyLimit, Path, Query, Request, State},
    http::{header, HeaderMap, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use subtle::ConstantTimeEq;
use tauri::ipc::{CallbackFn, InvokeBody, InvokeResponse, InvokeResponseBody};
use tauri::webview::InvokeRequest;
use tauri::{AppHandle, Listener, Manager, Webview};
use tokio::sync::{oneshot, Semaphore};

const EVENT_CAPACITY: usize = 128;
const MAX_CHANNEL_BYTES: usize = 16 * 1024 * 1024;
const CHANNEL_PREFIX: &str = "__CHANNEL__:";
const EVENTS: &[&str] = &[
    "provider-switched", "universal-provider-synced", "profile-applied", "codex-unify-migration-finished",
    "webdav-sync-status-updated", "s3-sync-status-updated", "proxy-provider-auto-switched",
    "mode-changed", "proxy-official-warning", "proxy-loopback-hijacked", "usage-log-recorded",
    "usage-cache-updated", "session-index-status",
    "tool-lifecycle-progress", "deeplink-pending", "app-update-ready", "configLoadError",
];

#[derive(Clone, Serialize)]
struct WorkspaceEvent {
    sequence: u64,
    event: &'static str,
    payload: Value,
}

#[derive(Default)]
struct EventQueue {
    sequence: u64,
    events: VecDeque<WorkspaceEvent>,
}

#[derive(Serialize)]
struct ChannelMessage {
    index: usize,
    message: Value,
}

struct ChannelBuffer {
    expires: Instant,
    size: usize,
    overflow: bool,
    messages: Vec<ChannelMessage>,
}

impl Default for ChannelBuffer {
    fn default() -> Self {
        Self { expires: Instant::now() + Duration::from_secs(120), size: 0, overflow: false, messages: Vec::new() }
    }
}

type ChannelRegistry = Mutex<HashMap<u32, ChannelBuffer>>;

#[derive(Clone)]
struct Workspace {
    app: AppHandle,
    authorization: Arc<[u8]>,
    events: Arc<Mutex<EventQueue>>,
    in_flight: Arc<Semaphore>,
    chat_in_flight: Arc<Semaphore>,
}

#[derive(Deserialize)]
struct Invocation {
    command: String,
    #[serde(default)]
    args: Value,
}

#[derive(Deserialize)]
struct EventCursor {
    after: Option<u64>,
}

#[derive(Deserialize)]
struct ImportTarget {
    app: Option<String>,
}

pub(crate) fn start(app: &AppHandle) {
    let Ok(token) = std::env::var("CC_SWITCH_MOBILE_TOKEN") else {
        return;
    };
    if !valid_token(&token) {
        log::error!("CC Switch mobile workspace requires a random token of at least 32 ASCII characters");
        return;
    }
    let port = match std::env::var("CC_SWITCH_MOBILE_PORT") {
        Ok(value) => match value.parse::<u16>() {
            Ok(port) if port > 0 => port,
            _ => {
                log::error!("CC_SWITCH_MOBILE_PORT must be a nonzero TCP port");
                return;
            }
        },
        Err(_) => 8766,
    };

    let state = Workspace {
        app: app.clone(),
        authorization: format!("Bearer {token}").into_bytes().into(),
        events: Default::default(),
        in_flight: Arc::new(Semaphore::new(16)),
        chat_in_flight: Arc::new(Semaphore::new(2)),
    };
    app.manage(ChannelRegistry::default());
    for &event in EVENTS {
        let queue = state.events.clone();
        app.listen_any(event, move |message| {
            if let Ok(mut queue) = queue.lock() {
                queue.sequence += 1;
                let sequence = queue.sequence;
                if queue.events.len() == EVENT_CAPACITY {
                    queue.events.pop_front();
                }
                queue.events.push_back(WorkspaceEvent {
                    sequence,
                    event,
                    payload: serde_json::from_str(message.payload()).unwrap_or(Value::Null),
                });
            }
        });
    }
    let api = Router::new()
        .route("/mobile-api/events", get(events))
        .route("/mobile-api/channels/:id", get(channel_messages))
        .route("/mobile-api/invoke", post(invoke))
        .route("/mobile-api/chat", post(chat::stream))
        .route("/mobile-api/files/:kind", post(import_file))
        .route("/mobile-api/files/config", get(export_config))
        .layer(DefaultBodyLimit::max(8 * 1024 * 1024))
        .route_layer(middleware::from_fn_with_state(state.clone(), authenticate));
    let routes = Router::new()
        .route("/", get(index))
        .route("/assets/*path", get(asset))
        .merge(api)
        .with_state(state);
    tauri::async_runtime::spawn(async move {
        let address = SocketAddrV4::new(Ipv4Addr::LOCALHOST, port);
        let result = async {
            let listener = tokio::net::TcpListener::bind(address).await?;
            log::info!("CC Switch mobile workspace listening on {address}");
            axum::serve(listener, routes).await
        }.await;
        if let Err(error) = result {
            log::error!("CC Switch mobile workspace could not start: {error}");
        }
    });
}

fn valid_token(token: &str) -> bool {
    token.len() >= 32 && token.len() <= 256 && token.bytes().all(|byte| (33..=126).contains(&byte))
}

fn authorized(workspace: &Workspace, headers: &HeaderMap) -> bool {
    headers.get(header::AUTHORIZATION).is_some_and(|value| {
        bool::from(value.as_bytes().ct_eq(&workspace.authorization))
    })
}

async fn authenticate(State(workspace): State<Workspace>, request: Request, next: Next) -> Response {
    if !authorized(&workspace, request.headers()) {
        return refuse(StatusCode::UNAUTHORIZED, "authentication_required");
    }
    next.run(request).await
}

fn private_response(response: impl IntoResponse) -> Response {
    let mut response = response.into_response();
    response.headers_mut().insert(header::CACHE_CONTROL, "no-store".parse().unwrap());
    response.headers_mut().insert(header::X_CONTENT_TYPE_OPTIONS, "nosniff".parse().unwrap());
    response
}

fn refuse(status: StatusCode, message: &str) -> Response {
    private_response((status, Json(json!({ "error": message }))))
}

async fn index(State(workspace): State<Workspace>) -> Response {
    let mut response = embedded_asset(&workspace.app, "mobile.html".into());
    response.headers_mut().insert(header::CONTENT_SECURITY_POLICY, concat!(
        "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; ",
        "img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self'; ",
        "base-uri 'none'; frame-ancestors 'none'; object-src 'none'; form-action 'none'"
    ).parse().unwrap());
    response
}

async fn asset(State(workspace): State<Workspace>, Path(path): Path<String>) -> Response {
    if !path.split('/').all(|part| !part.is_empty() && part != "." && part != ".." &&
        part.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"._-".contains(&byte)))
    {
        return StatusCode::NOT_FOUND.into_response();
    }
    embedded_asset(&workspace.app, format!("assets/{path}"))
}

fn embedded_asset(app: &AppHandle, path: String) -> Response {
    let Some(asset) = app.asset_resolver().get(path) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    private_response(([(header::CONTENT_TYPE, asset.mime_type)], asset.bytes))
}

async fn events(
    State(workspace): State<Workspace>, Query(cursor): Query<EventCursor>,
) -> Response {
    let Ok(queue) = workspace.events.lock() else {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    };
    let items: Vec<_> = match cursor.after {
        Some(after) => queue.events.iter().filter(|item| item.sequence > after).collect(),
        None => Vec::new(),
    };
    private_response(Json(json!({
        "sequence": queue.sequence, "events": items, "platform": std::env::consts::OS,
    })))
}

async fn channel_messages(
    State(workspace): State<Workspace>, Path(id): Path<u32>,
) -> Response {
    let registry = workspace.app.state::<ChannelRegistry>();
    let Ok(mut registry) = registry.lock() else {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    };
    registry.retain(|_, channel| channel.expires > Instant::now());
    let Some(channel) = registry.get_mut(&id) else {
        return refuse(StatusCode::NOT_FOUND, "channel_expired");
    };
    private_response(Json(std::mem::take(&mut channel.messages)))
}

fn allowed_command(command: &str) -> bool {
    matches!(command, "plugin:app|version" | "plugin:app|name" | "plugin:app|tauri_version" |
        "plugin:app|bundle_type" | "plugin:path|resolve_directory" | "plugin:path|join" |
        "plugin:updater|check" |
        "plugin:path|resolve" | "plugin:path|normalize")
        || (!command.is_empty() && command.len() <= 100
            && command.bytes().all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_'))
}

static NEXT_CHANNEL_ID: AtomicU32 = AtomicU32::new(0x8000_0000);

fn remap_channels(value: &mut Value, channels: &mut Vec<(u32, u32)>) {
    match value {
        Value::String(text) => {
            if let Some(client) = text.strip_prefix(CHANNEL_PREFIX).and_then(|id| id.parse::<u32>().ok()) {
                let host = NEXT_CHANNEL_ID.fetch_add(1, Ordering::Relaxed);
                *text = format!("{CHANNEL_PREFIX}{host}");
                channels.push((client, host));
            }
        }
        Value::Array(values) => values.iter_mut().for_each(|value| remap_channels(value, channels)),
        Value::Object(values) => values.values_mut().for_each(|value| remap_channels(value, channels)),
        _ => {}
    }
}

fn json_response(body: &InvokeResponseBody) -> Value {
    match body {
        InvokeResponseBody::Json(text) => serde_json::from_str(text).unwrap_or(Value::Null),
        InvokeResponseBody::Raw(bytes) => json!(bytes),
    }
}

pub(crate) fn capture_channel(
    webview: &Webview, callback: CallbackFn, index: usize, body: &InvokeResponseBody,
) -> bool {
    let Some(registry) = webview.try_state::<ChannelRegistry>() else { return false; };
    let Ok(mut registry) = registry.lock() else { return false; };
    let Some(channel) = registry.get_mut(&callback.0) else { return false; };
    let size = match body {
        InvokeResponseBody::Json(body) => body.len(),
        InvokeResponseBody::Raw(body) => body.len().saturating_mul(4),
    };
    channel.size = channel.size.saturating_add(size);
    if channel.size > MAX_CHANNEL_BYTES {
        channel.overflow = true;
    } else {
        channel.messages.push(ChannelMessage { index, message: json_response(body) });
    }
    true
}

async fn invoke(
    State(workspace): State<Workspace>, Json(request): Json<Invocation>,
) -> Response {
    invoke_command(workspace, request).await
}

async fn import_file(
    State(workspace): State<Workspace>, Path(kind): Path<String>,
    Query(target): Query<ImportTarget>, bytes: Bytes,
) -> Response {
    let (name, command) = match kind.as_str() {
        "sql" => ("import.sql", "import_config_from_file"),
        "zip" => ("import.zip", "install_skills_from_zip"),
        _ => return refuse(StatusCode::NOT_FOUND, "unknown_file_type"),
    };
    if bytes.is_empty() {
        return refuse(StatusCode::BAD_REQUEST, "empty_file");
    }
    let Ok(directory) = tempfile::tempdir() else {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    };
    let path = directory.path().join(name);
    if tokio::fs::write(&path, bytes).await.is_err() {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    }
    let args = if let Some(app) = target.app {
        json!({ "filePath": path, "currentApp": app })
    } else {
        json!({ "filePath": path })
    };
    let response = invoke_command(workspace, Invocation { command: command.into(), args }).await;
    drop(directory);
    response
}

async fn export_config(State(workspace): State<Workspace>) -> Response {
    let Ok(directory) = tempfile::tempdir() else {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    };
    let path = directory.path().join("cc-switch.sql");
    let reply = invoke_command(workspace, Invocation {
        command: "export_config_to_file".into(), args: json!({ "filePath": path }),
    }).await;
    if !reply.status().is_success() {
        return reply;
    }
    match tokio::fs::read(&path).await {
        Ok(bytes) => private_response(([(header::CONTENT_TYPE, "application/octet-stream")], Body::from(bytes))),
        Err(_) => refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable"),
    }
}

async fn invoke_command(workspace: Workspace, mut request: Invocation) -> Response {
    if !allowed_command(&request.command) || !(request.args.is_object() || request.args.is_null()) {
        return refuse(StatusCode::BAD_REQUEST, "invalid_command");
    }
    let Ok(_permit) = workspace.in_flight.try_acquire() else {
        return refuse(StatusCode::TOO_MANY_REQUESTS, "host_busy");
    };

    // Only the two existing typed streaming commands carry channel identifiers.
    let mut channels = Vec::new();
    let background_channel = request.command == "start_mcp_connectivity_checks";
    if background_channel || request.command == "stream_session_messages" {
        if let Some(args) = request.args.as_object_mut() {
            for (key, value) in args {
                if key == "onChunk" || key == "onResult" || key == "onEvent" {
                    remap_channels(value, &mut channels);
                }
            }
        }
    }
    let registry = workspace.app.state::<ChannelRegistry>();
    if let Ok(mut registry) = registry.lock() {
        registry.retain(|_, channel| channel.expires > Instant::now());
        if registry.len() + channels.len() > 64 {
            return refuse(StatusCode::TOO_MANY_REQUESTS, "host_busy");
        }
        registry.extend(channels.iter().map(|(_, id)| (*id, ChannelBuffer::default())));
    }
    let (send, receive) = oneshot::channel();
    let app = workspace.app.clone();
    let scheduled = workspace.app.run_on_main_thread(move || {
        let Some(view) = app.get_webview_window("main") else { return; };
        let Ok(url) = view.url() else { return; };
        let local_url = matches!(url.host_str(), Some("localhost" | "tauri.localhost"))
            && matches!(url.scheme(), "tauri" | "http" | "https");
        if !local_url { return; }
        view.on_message(InvokeRequest {
            cmd: request.command,
            callback: CallbackFn(0),
            error: CallbackFn(0),
            url,
            body: InvokeBody::Json(if request.args.is_null() { json!({}) } else { request.args }),
            headers: HeaderMap::new(),
            invoke_key: app.invoke_key().to_owned(),
        }, Box::new(move |_, _, reply, _, _| { let _ = send.send(reply); }));
    });
    let result = if scheduled.is_ok() {
        tokio::time::timeout(Duration::from_secs(90), receive).await.ok().and_then(Result::ok)
    } else {
        None
    };
    let mut overflow = false;
    let mut output = HashMap::new();
    let mut background = HashMap::new();
    if let Ok(mut registry) = registry.lock() {
        for (client, host) in channels {
            if background_channel && matches!(&result, Some(InvokeResponse::Ok(_))) {
                background.insert(client, host);
            } else if let Some(buffer) = registry.remove(&host) {
                overflow |= buffer.overflow;
                output.insert(client, buffer.messages);
            }
        }
    }
    if overflow {
        return refuse(StatusCode::PAYLOAD_TOO_LARGE, "channel_too_large");
    }
    match result {
        Some(InvokeResponse::Ok(value)) => private_response(Json(json!({
            "value": json_response(&value), "channels": output, "background": background,
        }))),
        Some(InvokeResponse::Err(error)) => private_response((StatusCode::UNPROCESSABLE_ENTITY, Json(json!({
            "error": error.0,
        })))),
        None => refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transport_does_not_dispatch_arbitrary_plugins() {
        assert!(allowed_command("switch_provider"));
        assert!(allowed_command("plugin:app|version"));
        assert!(!allowed_command("plugin:process|exit"));
        assert!(!allowed_command("plugin:event|emit"));
        assert!(!allowed_command("switch_provider\n"));
    }
}
