use reqwest::{Client, StatusCode};
use serde_json::{Value, json};
use std::io::Write as _;
use syncstr_headless::store::Store;

struct Agent {
    _root: tempfile::TempDir,
    store: Store,
    client: Client,
    url: String,
    server: tokio::task::JoinHandle<()>,
}

impl Drop for Agent {
    fn drop(&mut self) {
        self.server.abort();
    }
}

impl Agent {
    async fn start() -> anyhow::Result<Self> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let root = tempfile::tempdir()?;
        let store = Store::open(root.path())?;
        let router = syncstr_headless::host_api::mcp_router(store.clone());
        let socket = std::net::TcpListener::bind("127.0.0.1:0")?;
        let url = format!("http://{}/mcp", socket.local_addr()?);
        let server = tokio::spawn(async move {
            syncstr_headless::host_api::listener(socket)
                .unwrap()
                .serve(router.into_make_service())
                .await
                .unwrap();
        });
        Ok(Self {
            _root: root,
            store,
            client: Client::builder().no_proxy().build()?,
            url,
            server,
        })
    }

    async fn add(&self, title: &str, album: &str, artist: &str) -> anyhow::Result<()> {
        let mut entry: Value =
            serde_json::from_slice(include_bytes!("../fixtures/local-entry.json"))?;
        let bytes = format!("{album}/{title}");
        entry["track"]["id"] = json!(format!("track-{bytes}"));
        entry["track"]["title"] = json!(title);
        entry["track"]["album"] = json!(album);
        entry["track"]["albumId"] = json!(format!("album-{album}"));
        entry["track"]["artist"] = json!(artist);
        entry["track"]["size"] = json!(bytes.len());
        entry["sha256"] = json!(hex::encode(<sha2::Sha256 as sha2::Digest>::digest(&bytes)));
        let mut file = self.store.stage().await?;
        file.write_all(bytes.as_bytes())?;
        self.store
            .commit(serde_json::from_value(entry)?, file, false)
            .await?;
        Ok(())
    }

    async fn send(&self, message: Value) -> anyhow::Result<reqwest::Response> {
        Ok(self.client.post(&self.url).json(&message).send().await?)
    }

    async fn find(&self, arguments: Value) -> anyhow::Result<Value> {
        let reply: Value = self
            .send(json!({"jsonrpc": "2.0", "id": 7, "method": "tools/call",
                "params": {"name": "find_album", "arguments": arguments}}))
            .await?
            .json()
            .await?;
        assert_eq!(reply["id"], 7);
        Ok(reply["result"]["structuredContent"].clone())
    }
}

#[tokio::test]
async fn an_agent_learns_whether_the_library_holds_an_album() -> anyhow::Result<()> {
    let agent = Agent::start().await?;
    agent
        .add(
            "Splattack!",
            "Splatoon ORIGINAL SOUNDTRACK -Splatune-",
            "Squid Squad",
        )
        .await?;
    agent
        .add(
            "Ink Me Up",
            "Splatoon ORIGINAL SOUNDTRACK -Splatune-",
            "Squid Squad",
        )
        .await?;
    agent.add("City", "CITY", "Another Artist").await?;

    let init: Value = agent
        .send(json!({"jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                "clientInfo": {"name": "test", "version": "0"}}}))
        .await?
        .json()
        .await?;
    assert_eq!(init["result"]["protocolVersion"], "2025-06-18");
    assert!(init["result"]["capabilities"]["tools"].is_object());

    let notified = agent
        .send(json!({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        .await?;
    assert_eq!(notified.status(), StatusCode::ACCEPTED);

    let tools: Value = agent
        .send(json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}))
        .await?
        .json()
        .await?;
    assert_eq!(tools["result"]["tools"][0]["name"], "find_album");
    assert_eq!(
        tools["result"]["tools"][0]["annotations"]["readOnlyHint"],
        true
    );

    let found = agent.find(json!({"title": "ＳＰＬＡＴＵＮＥ"})).await?;
    assert_eq!(found["found"], true);
    assert_eq!(
        found["albums"],
        json!([{"title": "Splatoon ORIGINAL SOUNDTRACK -Splatune-",
            "albumArtist": "Squid Squad", "tracks": 2}])
    );

    let by_artist = agent
        .find(json!({"title": "splatune", "artist": "another"}))
        .await?;
    assert_eq!(by_artist["found"], false);
    assert_eq!(by_artist["albums"], json!([]));

    let missing = agent.find(json!({"title": "J-POP"})).await?;
    assert_eq!(missing["found"], false);
    Ok(())
}

#[tokio::test]
async fn the_endpoint_refuses_browsers_and_malformed_calls() -> anyhow::Result<()> {
    let agent = Agent::start().await?;
    let list = json!({"jsonrpc": "2.0", "id": 1, "method": "tools/list"});

    let browser = agent
        .client
        .post(&agent.url)
        .header("Origin", "https://evil.example.test")
        .json(&list)
        .send()
        .await?;
    assert_eq!(browser.status(), StatusCode::FORBIDDEN);

    let get = agent.client.get(&agent.url).send().await?;
    assert_eq!(get.status(), StatusCode::METHOD_NOT_ALLOWED);
    assert_eq!(get.headers()["allow"], "POST");

    let unknown: Value = agent
        .send(json!({"jsonrpc": "2.0", "id": 2, "method": "resources/list"}))
        .await?
        .json()
        .await?;
    assert_eq!(unknown["error"]["code"], -32601);

    let no_title: Value = agent
        .send(json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": {"name": "find_album", "arguments": {"title": "  "}}}))
        .await?
        .json()
        .await?;
    assert_eq!(no_title["error"]["code"], -32602);

    let garbage: Value = agent
        .client
        .post(&agent.url)
        .header("Content-Type", "application/json")
        .body("{")
        .send()
        .await?
        .json()
        .await?;
    assert_eq!(garbage["error"]["code"], -32700);
    Ok(())
}
