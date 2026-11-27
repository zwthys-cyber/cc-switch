use std::convert::Infallible;
use std::time::Duration;

use axum::{
    extract::State,
    http::StatusCode,
    response::{sse::{Event, KeepAlive, Sse}, IntoResponse, Response},
    Json,
};
use futures::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::Manager;

use crate::{
    commands::CodexOAuthState,
    proxy::{
        http_client,
        providers::codex_oauth_auth::{CODEX_OAUTH_CLIENT_VERSION, CODEX_OAUTH_ORIGINATOR},
        sse::{strip_sse_field, SseBuffer},
    },
};

use super::{private_response, refuse, Workspace};

const RESPONSES_URL: &str = "https://chatgpt.com/backend-api/codex/responses";
const MAX_MESSAGES: usize = 40;
const MAX_INPUT_BYTES: usize = 64 * 1024;
const MAX_MESSAGE_BYTES: usize = 16 * 1024;

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Role {
    User,
    Assistant,
}

#[derive(Deserialize)]
struct Message {
    role: Role,
    text: String,
}

#[derive(Deserialize)]
pub(super) struct ChatRequest {
    model: String,
    messages: Vec<Message>,
}

impl ChatRequest {
    fn into_payload(self) -> Option<Value> {
        let model = self.model;
        if !model.starts_with("gpt-")
            || model.len() > 64
            || !model.bytes().all(|byte| byte.is_ascii_alphanumeric() || b".-".contains(&byte))
            || self.messages.is_empty()
            || self.messages.len() > MAX_MESSAGES
            || !matches!(self.messages.last()?.role, Role::User)
        {
            return None;
        }
        let mut input = Vec::with_capacity(self.messages.len());
        let mut input_bytes = 0;
        for (index, message) in self.messages.into_iter().enumerate() {
            input_bytes += message.text.len();
            if message.text.trim().is_empty()
                || message.text.len() > MAX_MESSAGE_BYTES
                || input_bytes > MAX_INPUT_BYTES
            {
                return None;
            }
            let (role, kind) = match (index % 2, message.role) {
                (0, Role::User) => ("user", "input_text"),
                (1, Role::Assistant) => ("assistant", "output_text"),
                _ => return None,
            };
            input.push(json!({
                "type": "message", "role": role,
                "content": [{ "type": kind, "text": message.text }],
            }));
        }
        Some(json!({
            "model": model, "input": input, "instructions": "Answer helpfully in the user's language.",
            "tools": [], "parallel_tool_calls": false, "store": false, "stream": true,
            "include": ["reasoning.encrypted_content"],
        }))
    }
}

enum ChatEvent {
    Delta(String),
    Complete,
    Failed,
}

fn decode_event(block: &str) -> Option<ChatEvent> {
    let data = block.lines()
        .filter_map(|line| strip_sse_field(line, "data"))
        .collect::<Vec<_>>()
        .join("\n");
    let event: Value = serde_json::from_str(&data).ok()?;
    match event.get("type")?.as_str()? {
        "response.output_text.delta" | "response.refusal.delta" => {
            Some(ChatEvent::Delta(event.get("delta")?.as_str()?.to_owned()))
        }
        "response.completed" => Some(ChatEvent::Complete),
        "error" | "response.failed" | "response.incomplete" => Some(ChatEvent::Failed),
        _ => None,
    }
}

pub(super) async fn stream(State(workspace): State<Workspace>, Json(request): Json<ChatRequest>) -> Response {
    let Some(payload) = request.into_payload() else {
        return refuse(StatusCode::BAD_REQUEST, "invalid_chat");
    };
    let Ok(permit) = workspace.chat_in_flight.clone().try_acquire_owned() else {
        return refuse(StatusCode::TOO_MANY_REQUESTS, "chat_busy");
    };
    let Some(state) = workspace.app.try_state::<CodexOAuthState>() else {
        return refuse(StatusCode::SERVICE_UNAVAILABLE, "host_unavailable");
    };
    let manager = &state.0;
    let Some(id) = manager.default_account_id().await else {
        return refuse(StatusCode::PRECONDITION_FAILED, "codex_login_required");
    };
    let (Ok(token), Ok(account)) = tokio::join!(
        manager.get_valid_token_for_account(&id),
        manager.chatgpt_account_id_for_account(&id)
    ) else {
        return refuse(StatusCode::PRECONDITION_FAILED, "codex_login_required");
    };
    let upstream = http_client::get().post(RESPONSES_URL)
        .bearer_auth(token)
        .header("chatgpt-account-id", account)
        .header("originator", CODEX_OAUTH_ORIGINATOR)
        .header("version", CODEX_OAUTH_CLIENT_VERSION)
        .header("accept", "text/event-stream")
        .timeout(Duration::from_secs(180))
        .json(&payload)
        .send()
        .await;
    let Ok(upstream) = upstream else {
        return refuse(StatusCode::BAD_GATEWAY, "codex_unreachable");
    };
    if !upstream.status().is_success() {
        let code = upstream.status().as_u16();
        return private_response((StatusCode::BAD_GATEWAY, Json(json!({
            "error": "codex_rejected", "upstreamStatus": code,
        }))));
    }

    let stream = async_stream::stream! {
        let _permit = permit;
        let mut body = upstream.bytes_stream();
        let mut buffer = SseBuffer::with_max_pending_bytes(512 * 1024);
        while let Some(Ok(chunk)) = body.next().await {
            if buffer.try_push_bytes(&chunk).is_err() {
                break;
            }
            while let Some(block) = buffer.next_block() {
                match decode_event(block) {
                    Some(ChatEvent::Delta(text)) => {
                        yield Ok::<_, Infallible>(Event::default().event("delta").data(json!(text).to_string()));
                    }
                    Some(ChatEvent::Complete) => {
                        yield Ok(Event::default().event("done").data("{}"));
                        return;
                    }
                    Some(ChatEvent::Failed) => {
                        yield Ok(Event::default().event("error").data("codex_failed"));
                        return;
                    }
                    None => {}
                }
            }
        }
        yield Ok(Event::default().event("error").data("stream_interrupted"));
    };
    let mut response = private_response(Sse::new(stream).keep_alive(KeepAlive::default()));
    response.headers_mut().insert("x-accel-buffering", "no".parse().unwrap());
    response.headers_mut().insert("cache-control", "no-store, no-transform".parse().unwrap());
    response
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_chat_history_without_enabling_tools() {
        let request: ChatRequest = serde_json::from_value(json!({
            "model": "gpt-6.2-sol",
            "messages": [
                {"role":"user","text":"Hi"},
                {"role":"assistant","text":"Hello"},
                {"role":"user","text":"Again"}
            ],
        })).unwrap();
        let payload = request.into_payload().unwrap();
        assert_eq!(payload["tools"], json!([]));
        assert_eq!(payload["store"], false);
        assert_eq!(payload["input"][1]["content"][0]["type"], "output_text");
    }

    #[test]
    fn reads_text_and_completion_without_exposing_reasoning() {
        assert!(matches!(decode_event("data: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}"), Some(ChatEvent::Delta(text)) if text == "你好"));
        assert!(matches!(decode_event("data: {\"type\":\"response.completed\"}"), Some(ChatEvent::Complete)));
        assert!(decode_event("data: {\"type\":\"response.reasoning_text.delta\",\"delta\":\"hidden\"}").is_none());
    }
}
