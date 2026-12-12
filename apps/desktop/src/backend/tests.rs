use crate::backend::host;

#[test]
fn only_https_origins_are_accepted() {
    assert_eq!(
        host::origin(" https://MUSIC.example.test:443/ ").unwrap(),
        "https://music.example.test"
    );
    assert_eq!(
        host::origin("https://music.example.test:8443").unwrap(),
        "https://music.example.test:8443"
    );
    for address in [
        "http://host",
        "https://me@host",
        "https://host?token",
        "https://host/#id",
        "https://host/files/..",
        "https://host:0",
        "https://host/path",
    ] {
        assert!(host::origin(address).is_err(), "{address}");
    }
}

#[tokio::test]
async fn real_host_refresh_and_verified_offline_save() -> anyhow::Result<()> {
    use crate::profile::{Profile, Snapshot};
    use std::io::Write as _;
    let temp = tempfile::tempdir()?;
    let store = syncstr_headless::store::Store::open(&temp.path().join("host"))?;
    let mut file = store.stage().await?;
    file.write_all(b"abc")?;
    let entry = store
        .commit(
            serde_json::from_slice(include_bytes!(
                "../../../../headless/fixtures/local-entry.json"
            ))?,
            file,
            false,
        )
        .await?;
    let cert = temp.path().join("identity");
    syncstr_headless::identity::initialize(&cert, "127.0.0.1")?;
    let tls = syncstr_headless::identity::tls(&cert).await?;
    let socket = std::net::TcpListener::bind("127.0.0.1:0")?;
    socket.set_nonblocking(true)?;
    let origin = format!("https://{}", socket.local_addr()?);
    let router = syncstr_headless::host_api::router(store, "https://ignored.example.test".into());
    let server =
        tokio::spawn(axum_server::from_tcp_rustls(socket, tls)?.serve(router.into_make_service()));
    let client = host::client()
        .add_root_certificate(reqwest::Certificate::from_pem(&std::fs::read(
            cert.join("tls.crt"),
        )?)?)
        .build()?;
    let info = host::inspect(&client, &origin).await?;
    let catalog = host::catalog(&client, &origin, &info.library, None)
        .await?
        .unwrap();
    assert_eq!(catalog.rows()?.tracks[0].title, "夜の音楽");
    assert!(
        host::catalog(&client, &origin, &info.library, Some(&catalog))
            .await?
            .is_none()
    );
    assert!(
        host::catalog(&client, &origin, "another-library", None)
            .await
            .is_err()
    );
    let base = temp.path().join("desktop");
    let mut profile = Profile::open(&base, Snapshot { origin, catalog })?;
    profile.commit(&base)?;
    let pin = (entry.track.id, entry.sha256);
    profile.save(&client, pin.clone()).await?;
    drop(profile);
    drop(client);
    server.abort();
    let _ = server.await;
    let client = host::client().build()?;
    let mut offline = Profile::load(&base)?.unwrap();
    assert!(offline.saves.saved.contains(&pin));
    let track = offline.entry(&pin.0, &pin.1)?;
    let path = offline.acquire(&client, track).await?;
    assert_eq!(std::fs::read(&path)?, b"abc");
    std::fs::write(&path, b"bad")?;
    assert!(offline.acquire(&client, track).await.is_err());
    offline.remove(pin)?;
    assert!(!path.exists());
    Ok(())
}

#[test]
fn playlists_resolve_only_exact_versions_and_hidden_albums_stay_out_of_browse() -> anyhow::Result<()>
{
    use serde_json::json;
    let entry: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../../headless/fixtures/local-entry.json"
    ))?;
    let hash = &entry["sha256"];
    let catalog: crate::backend::catalog::Catalog = serde_json::from_value(json!({
        "id":"test", "name":"Test", "marker":"one",
        "entries":[entry, {"track":{"id":"other","title":"Other","size":3,"suffix":"wav"},"sha256":hash}],
        "organization":{"choices":[{"subject":"fixture-album","kind":"visibility","parents":[],"value":"true","id":"hide"}],
            "aliases":{},"tracks":[],"trackAliases":{"legacy":"canonical","fixture-track":"canonical"}},
        "playlists":[{"id":"p", "name":"Playlist","kind":"manual","items":[
            {"id":"first","title":"Song","trackId":"legacy","sha256":hash},
            {"id":"again","title":"Song","trackId":"canonical","sha256":hash},
            {"id":"stale","title":"Song","trackId":"other","sha256":"0".repeat(64)},
            {"id":"missing","title":"Song","trackId":"removed","sha256":hash}
        ]}]
    }))?;
    let library = catalog.rows()?;
    assert_eq!(library.tracks.len(), 1);
    assert_eq!(library.tracks[0].id, "other");
    let album = library
        .albums
        .iter()
        .find(|a| a.id == "fixture-album")
        .unwrap();
    assert!(album.hidden);
    assert_eq!(album.tracks[0].number, Some(2));
    let items = &library.playlists[0].tracks;
    assert_ne!(items[0].id, items[1].id);
    assert_eq!(items[0].logical_id, "fixture-track");
    assert!(items[0].available && items[1].available);
    assert!(!items[2].available && !items[3].available);
    Ok(())
}
