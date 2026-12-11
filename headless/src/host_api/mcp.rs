//! A Model Context Protocol endpoint that lets an agent ask whether the library holds an album.
//! It is served on its own listener so the tailnet policy can grant an agent this port alone.

use super::Host;
use axum::{
    Json, Router,
    extract::State,
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
    routing::post,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{collections::BTreeMap, sync::Arc};

const PROTOCOL_VERSIONS: [&str; 3] = ["2025-11-25", "2025-06-18", "2025-03-26"];
const MAX_ALBUMS: usize = 20;

#[derive(Clone)]
struct Mcp {
    host: Host,
    /// Albums grouped from the catalog, keyed by the catalog tag they were built from.
    index: Arc<tokio::sync::Mutex<Option<Index>>>,
}

#[derive(Clone)]
struct Index {
    tag: String,
    albums: Arc<Vec<Album>>,
}

#[derive(Clone)]
struct Album {
    title: String,
    album_artist: String,
    artists: Vec<String>,
    tracks: usize,
}

pub fn router(store: crate::store::Store) -> Router {
    let mcp = Mcp {
        host: Host::new(store, String::new()),
        index: Default::default(),
    };
    Router::new()
        .route(
            "/mcp",
            post(message)
                .fallback(|| async { (StatusCode::METHOD_NOT_ALLOWED, [(header::ALLOW, "POST")]) }),
        )
        .layer(axum::extract::DefaultBodyLimit::max(64 * 1024))
        .with_state(mcp)
}

async fn message(State(mcp): State<Mcp>, headers: HeaderMap, body: axum::body::Bytes) -> Response {
    // The owner reads which client called and how, to set up and debug an agent's connector.
    let client = headers
        .get(header::USER_AGENT)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("-");
    // A browser page must not reach this endpoint through a tailnet device (DNS rebinding).
    if let Some(origin) = headers.get(header::ORIGIN) {
        eprintln!("MCP refused a request with Origin {origin:?} from {client}");
        return StatusCode::FORBIDDEN.into_response();
    }
    let Ok(request) = serde_json::from_slice::<Value>(&body) else {
        eprintln!("MCP could not parse a request from {client}");
        return Json(error(Value::Null, -32700, "Parse error")).into_response();
    };
    let method = request.get("method").and_then(Value::as_str).unwrap_or("");
    eprintln!(
        "MCP {method} from {client}, authorization {}",
        if headers.contains_key(header::AUTHORIZATION) {
            "sent"
        } else {
            "absent"
        }
    );
    let Some(id) = request.get("id").cloned() else {
        // Notifications and responses from the client need no answer.
        return StatusCode::ACCEPTED.into_response();
    };
    let params = request.get("params").cloned().unwrap_or(Value::Null);
    let reply = match method {
        "initialize" => {
            let asked = params.get("protocolVersion").and_then(Value::as_str);
            let version = asked
                .filter(|v| PROTOCOL_VERSIONS.contains(v))
                .unwrap_or(PROTOCOL_VERSIONS[0]);
            result(
                id,
                json!({
                    "protocolVersion": version,
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "syncstr", "version": env!("CARGO_PKG_VERSION")},
                }),
            )
        }
        "ping" => result(id, json!({})),
        "tools/list" => result(id, json!({"tools": [find_album_tool()]})),
        "tools/call" => call(&mcp, id, &params).await,
        _ => error(id, -32601, "Method not found"),
    };
    Json(reply).into_response()
}

fn find_album_tool() -> Value {
    json!({
        "name": "find_album",
        "title": "Find an album in the Syncstr library",
        "description": "Report whether the listener's Syncstr music library already holds an album, \
            for example before buying it. Matches part of the album title, ignoring case and \
            full-width letters, and can be narrowed by part of an artist name.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string", "description": "Part of the album title"},
                "artist": {"type": "string", "description": "Part of an artist name"},
            },
            "required": ["title"],
        },
        "annotations": {"readOnlyHint": true, "openWorldHint": false},
    })
}

async fn call(mcp: &Mcp, id: Value, params: &Value) -> Value {
    if params.get("name").and_then(Value::as_str) != Some("find_album") {
        return error(id, -32602, "Unknown tool");
    }
    let arguments = params.get("arguments").unwrap_or(&Value::Null);
    let title = arguments.get("title").and_then(Value::as_str);
    let artist = arguments.get("artist").and_then(Value::as_str);
    let Some(title) = title.filter(|t| !t.trim().is_empty()) else {
        return error(id, -32602, "title is required");
    };
    let albums = match mcp.albums().await {
        Ok(albums) => albums,
        Err(failure) => {
            eprintln!("MCP library read failed: {failure}");
            return result(
                id,
                json!({"content": [{"type": "text", "text": "Could not read the library."}], "isError": true}),
            );
        }
    };
    let found = find(&albums, title, artist);
    let structured = json!({
        "found": !found.is_empty(),
        "albums": found.iter().take(MAX_ALBUMS).map(|a| json!({
            "title": a.title,
            "albumArtist": a.album_artist,
            "tracks": a.tracks,
        })).collect::<Vec<_>>(),
        "more": found.len().saturating_sub(MAX_ALBUMS),
    });
    result(
        id,
        json!({
            "content": [{"type": "text", "text": structured.to_string()}],
            "structuredContent": structured,
        }),
    )
}

fn find<'a>(albums: &'a [Album], title: &str, artist: Option<&str>) -> Vec<&'a Album> {
    let title = fold(title);
    let artist = artist.map(fold).filter(|a| !a.is_empty());
    albums
        .iter()
        .filter(|a| fold(&a.title).contains(&title))
        .filter(|a| {
            artist.as_ref().is_none_or(|artist| {
                std::iter::once(&a.album_artist)
                    .chain(&a.artists)
                    .any(|name| fold(name).contains(artist))
            })
        })
        .collect()
}

/// Lowercases and maps full-width ASCII to ASCII, so "ＳＰＬＡＴＵＮＥ" matches "Splatune".
fn fold(text: &str) -> String {
    text.trim()
        .chars()
        .map(|c| match c {
            '\u{FF01}'..='\u{FF5E}' => char::from_u32(c as u32 - 0xFEE0).unwrap_or(c),
            '\u{3000}' => ' ',
            _ => c,
        })
        .flat_map(char::to_lowercase)
        .collect()
}

impl Mcp {
    async fn albums(&self) -> anyhow::Result<Arc<Vec<Album>>> {
        let snapshot = self.host.snapshot().await?;
        let tag = format!("{}.{}", snapshot.id, snapshot.marker);
        let mut index = self.index.lock().await;
        if let Some(Index {
            tag: cached,
            albums,
        }) = index.as_ref()
            && *cached == tag
        {
            return Ok(albums.clone());
        }
        let body = snapshot.body.clone();
        let albums = Arc::new(tokio::task::spawn_blocking(move || group(&body)).await??);
        *index = Some(Index {
            tag,
            albums: albums.clone(),
        });
        Ok(albums)
    }
}

#[derive(Deserialize)]
struct Catalog {
    entries: Vec<CatalogEntry>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CatalogEntry {
    track: CatalogTrack,
    imported_album: Option<ImportedAlbum>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CatalogTrack {
    artist: Option<String>,
    album: Option<String>,
    album_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ImportedAlbum {
    album_artist: Option<String>,
}

fn group(catalog: &[u8]) -> anyhow::Result<Vec<Album>> {
    let catalog: Catalog = serde_json::from_slice(catalog)?;
    let mut albums: BTreeMap<String, Album> = BTreeMap::new();
    for entry in catalog.entries {
        let track = entry.track;
        let title = track.album.unwrap_or_default();
        // Tracks outside any album still group by their album title.
        let key = track.album_id.unwrap_or_else(|| format!("title:{title}"));
        let artist = track.artist.unwrap_or_default();
        let album = albums.entry(key).or_insert_with(|| Album {
            title,
            album_artist: entry
                .imported_album
                .and_then(|a| a.album_artist)
                .unwrap_or_else(|| artist.clone()),
            artists: Vec::new(),
            tracks: 0,
        });
        album.tracks += 1;
        if !album.artists.contains(&artist) {
            album.artists.push(artist);
        }
    }
    Ok(albums.into_values().collect())
}

fn result(id: Value, result: Value) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "result": result})
}

fn error(id: Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

#[cfg(test)]
mod tests {
    #[test]
    fn folding_ignores_case_and_full_width_letters() {
        assert_eq!(
            super::fold("ＳＰＬＡＴＵＮＥ　Ｄｉｓｃ２"),
            "splatune disc2"
        );
        assert_eq!(super::fold(" Splatune "), "splatune");
    }
}
