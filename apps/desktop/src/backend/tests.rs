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
    let path = offline.prepare_playback(&client, &pin).await?;
    assert_eq!(std::fs::read(&path)?, b"abc");
    std::fs::write(&path, b"bad")?;
    assert!(offline.prepare_playback(&client, &pin).await.is_err());
    assert!(!offline.saves.saved.contains(&pin));
    assert!(offline.saves.pending.contains(&pin));
    std::fs::write(&path, b"abc")?;
    offline.save(&client, pin.clone()).await?;
    assert!(offline.saves.saved.contains(&pin));
    assert!(!offline.saves.pending.contains(&pin));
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

#[tokio::test]
async fn cancelling_an_album_keeps_completed_saves_and_discards_only_its_pending_pins()
-> anyhow::Result<()> {
    use crate::backend::{Command, Event, SaveJob};
    use crate::profile::{Profile, Snapshot};
    use serde_json::json;
    let temp = tempfile::tempdir()?;
    let base = temp.path().join("host-v1");
    let first: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../../headless/fixtures/local-entry.json"
    ))?;
    let hash = first["sha256"].as_str().unwrap();
    let catalog = serde_json::from_value(json!({
        "id":"test","name":"Test","marker":"one",
        "entries":[first,{"track":{"id":"second","albumId":"fixture-album","track":3,"title":"Second","size":3,"suffix":"wav"},"sha256":"b".repeat(64)}],
        "organization":{"choices":[],"aliases":{},"tracks":[]},"playlists":[]
    }))?;
    // A listening socket with no TLS response leaves the second transfer in progress.
    let socket = std::net::TcpListener::bind("127.0.0.1:0")?;
    let mut profile = Profile::open(
        &base,
        Snapshot {
            origin: format!("https://{}", socket.local_addr()?),
            catalog,
        },
    )?;
    profile.commit(&base)?;
    let rows = profile.snapshot.catalog.rows()?;
    let job = SaveJob::new(crate::i18n::SaveScope::Album, &rows.albums[0].tracks);
    let unrelated = ("third".to_string(), "c".repeat(64));
    let mut saves = profile.saves.clone();
    saves.pending.insert(unrelated.clone());
    profile.update_saves(saves)?;
    use sha2::Digest as _;
    let audio = base
        .join(format!("{:x}", sha2::Sha256::digest(b"test")))
        .join("audio")
        .join(format!("{hash}.wav"));
    std::fs::write(&audio, b"abc")?;
    assert!(profile.saves.saved.is_empty());
    let root = temp.path().to_owned();
    let (send, commands) = std::sync::mpsc::channel();
    let (events, receive) = async_channel::unbounded();
    let (output, _) = std::sync::mpsc::channel();
    let (generation, changes) = tokio::sync::watch::channel(0);
    let worker =
        std::thread::spawn(move || super::worker::run(root, commands, events, output, changes));
    send.send((Command::Save(job.clone()), 0))?;
    tokio::time::timeout(std::time::Duration::from_secs(10), async {
        while let Ok(event) = receive.recv().await {
            if matches!(event,Event::Saving(_,ref pin) if pin.0=="second") {
                return;
            }
        }
        panic!("worker stopped before starting the second track");
    })
    .await?;
    generation.send_replace(1);
    send.send((Command::Discard(job.clone()), 1))?;
    send.send((Command::Shutdown, 1))?;
    worker.join().unwrap()?;
    let after = Profile::load(&base)?.unwrap();
    assert_eq!(
        after.saves.saved.into_iter().collect::<Vec<_>>(),
        [job.pins[0].clone()]
    );
    assert_eq!(
        after.saves.pending.into_iter().collect::<Vec<_>>(),
        [unrelated]
    );
    assert_eq!(std::fs::read(audio)?, b"abc");
    Ok(())
}

#[test]
fn only_a_nonempty_music_folder_replaces_the_library_and_plays_in_place() -> anyhow::Result<()> {
    use super::{Command, Event, audio};
    let temp = tempfile::tempdir()?;
    let music = temp.path().join("Music");
    let album = music.join("夜の輪郭");
    let empty = temp.path().join("Empty");
    std::fs::create_dir_all(&album)?;
    std::fs::create_dir(&empty)?;
    std::fs::write(empty.join("broken.mp3"), b"not audio")?;
    // One second of mono 8 kHz, 16-bit PCM without tags.
    let mut wav = b"RIFF\xa4\x3e\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0\x40\x1f\0\0\x80\x3e\0\0\x02\0\x10\0data\x80\x3e\0\0".to_vec();
    wav.resize(16_044, 0);
    let first = album.join("2 Moon.wav");
    std::fs::write(&first, &wav)?;
    std::fs::write(album.join("10 Night.WAV"), &wav)?;
    let root = temp.path().join("profile");
    let (send, commands) = std::sync::mpsc::channel();
    let (events, receive) = async_channel::unbounded();
    let (output, audio) = std::sync::mpsc::channel();
    let (generation, changes) = tokio::sync::watch::channel(0);
    let worker_root = root.clone();
    let worker = std::thread::spawn(move || {
        super::worker::run(worker_root, commands, events, output, changes)
    });
    send.send((Command::Scan(music.clone()), 0))?;
    let library = loop {
        match receive.recv_blocking()? {
            Event::Library(library, _, _) => break library,
            Event::Busy(_, false) => panic!("scan finished without a library"),
            _ => {}
        }
    };
    assert_eq!(library.albums.len(), 1);
    assert_eq!(library.albums[0].title, "夜の輪郭");
    assert_eq!(library.tracks.len(), 2);
    assert_eq!(library.tracks[0].title, "2 Moon");
    assert_eq!(library.tracks[0].seconds, Some(1));
    // A cancelled folder choice must not replace the active source either.
    generation.send_replace(1);
    send.send((Command::Scan(album), 0))?;
    send.send((Command::Scan(empty), 1))?;
    send.send((Command::Play(library.tracks[0].clone()), 1))?;
    send.send((Command::Shutdown, 0))?;
    worker.join().unwrap()?;
    assert!(
        std::iter::from_fn(|| receive.try_recv().ok())
            .any(|e| matches!(e, Event::ScanEmpty(_, name) if name == "Empty"))
    );
    assert!(audio.try_iter().any(
        |cmd| matches!(cmd, audio::Command::Play { asset, local: true, .. } if asset == first)
    ));
    assert_eq!(
        crate::profile::read_json(&root.join("host-v1/folder.json"))?,
        Some(music)
    );
    assert_eq!(std::fs::read(first)?, wav);
    Ok(())
}
