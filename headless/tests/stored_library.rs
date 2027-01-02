#![cfg(feature = "p2p")]
//! Hosts upgrade and roll back on the same database. One unreadable record fails the whole catalog,
//! so open a library written by an earlier release.

use serde_json::{Value, json};
use sha2::{Digest as _, Sha256};
use std::{collections::BTreeMap, io::Write as _, path::Path};
use syncstr_headless::{model::Entry, organization::Organization, peer::Identity, store::Store};

// Made up for this fixture; belongs to no host.
const KEY: [u8; 32] = [7; 32];
const SOURCE: &str = "0123456789ABCDEF";
const IDS: [&str; 4] = [
    "2fef9fc8-fedb-5a40-8af2-2243918d2af9",
    "6988c811-5320-5ac7-a3a2-53709e442284",
    "b894f39e-0eca-5046-bfdc-a1aa5b701e9a",
    "e629750a-9b18-523d-9148-61a970c51ca8",
];

async fn serve(database: &Path) -> anyhow::Result<(tempfile::TempDir, Value)> {
    let root = tempfile::tempdir()?;
    std::fs::copy(database, root.path().join("node.sqlite"))?;
    let _ = rustls::crypto::ring::default_provider().install_default();
    let store = Store::open(root.path())?;
    let router = syncstr_headless::host_api::router(store, "https://music.example.test".into());
    let socket = std::net::TcpListener::bind("127.0.0.1:0")?;
    let url = format!("http://{}/api/v1/catalog", socket.local_addr()?);
    let server = tokio::spawn(async move {
        syncstr_headless::host_api::listener(socket)?
            .serve(router.into_make_service())
            .await?;
        anyhow::Ok(())
    });
    let response = reqwest::Client::builder()
        .no_proxy()
        .build()?
        .get(url)
        .send()
        .await;
    let catalog = async { response?.error_for_status()?.json::<Value>().await }.await;
    server.abort();
    let _ = server.await;
    let mut catalog = catalog?;
    catalog.as_object_mut().unwrap().remove("marker");
    Ok((root, catalog))
}

fn tables(database: &Path) -> anyhow::Result<BTreeMap<String, Vec<String>>> {
    let db = rusqlite::Connection::open(database)?;
    let mut result = BTreeMap::new();
    let mut schema =
        db.prepare("SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name")?;
    for table in schema.query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
    })? {
        let (name, sql) = table?;
        let mut rows = vec![sql];
        let mut statement = db.prepare(&format!(
            "SELECT rowid, * FROM \"{}\" ORDER BY rowid",
            name.replace('"', "\"\"")
        ))?;
        let columns = statement.column_count();
        for row in statement.query_map([], |row| {
            (0..columns)
                .map(|column| {
                    use rusqlite::types::ValueRef;
                    Ok(match row.get_ref(column)? {
                        ValueRef::Null => "Null".into(),
                        ValueRef::Integer(v) => format!("Integer({v})"),
                        ValueRef::Real(v) => format!("Real({v:?})"),
                        ValueRef::Text(v) => format!("Text({})", v.escape_ascii()),
                        ValueRef::Blob(v) => format!("Blob({})", v.escape_ascii()),
                    })
                })
                .collect::<rusqlite::Result<Vec<_>>>()
                .map(|values| values.join(" | "))
        })? {
            rows.push(row?);
        }
        result.insert(name, rows);
    }
    result.insert(
        "PRAGMA user_version".into(),
        vec![
            db.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))?
                .to_string(),
        ],
    );
    Ok(result)
}

fn assert_kept(before: &BTreeMap<String, Vec<String>>, after: &BTreeMap<String, Vec<String>>) {
    // Tables added by a newer release are fine: the earlier release ignores them.
    for (table, rows) in before {
        assert_eq!(after.get(table), Some(rows), "table {table}");
    }
}

fn unpack() -> anyhow::Result<tempfile::TempDir> {
    // Read at run time so the generator also compiles in a checkout without the fixture.
    let root = tempfile::tempdir()?;
    let bytes = std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/stored_library/node.sqlite.gz"
    ))?;
    std::io::copy(
        &mut flate2::read::GzDecoder::new(bytes.as_slice()),
        &mut std::fs::File::create(root.path().join("node.sqlite"))?,
    )?;
    Ok(root)
}

#[tokio::test]
async fn an_earlier_library_is_served_whole_and_left_unchanged() -> anyhow::Result<()> {
    let root = unpack()?;
    let before = tables(&root.path().join("node.sqlite"))?;
    let expected: Value = serde_json::from_slice(&std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/stored_library/catalog.json"
    ))?)?;
    let (first, catalog) = serve(&root.path().join("node.sqlite")).await?;
    assert_eq!(catalog, expected);
    assert_kept(&before, &tables(&first.path().join("node.sqlite"))?);
    let (second, catalog) = serve(&first.path().join("node.sqlite")).await?;
    assert_eq!(catalog, expected);
    assert_kept(&before, &tables(&second.path().join("node.sqlite"))?);
    Ok(())
}

#[tokio::test]
async fn records_written_now_match_the_earlier_ones() -> anyhow::Result<()> {
    let root = unpack()?;
    let database = root.path().join("node.sqlite");
    let before = tables(&database)?;
    let store = Store::open(root.path())?;
    let db = rusqlite::Connection::open(&database)?;
    let mut statement = db.prepare("SELECT payload FROM tracks ORDER BY id")?;
    let payloads = statement
        .query_map([], |row| row.get::<_, Vec<u8>>(0))?
        .collect::<Result<Vec<_>, _>>()?;
    let entries = store.catalog().await?.entries;
    assert_eq!(entries.len(), payloads.len());
    for (entry, payload) in entries.iter().zip(payloads) {
        assert_eq!(
            serde_json::to_vec(entry)?,
            payload,
            "track {}",
            entry.track.id
        );
    }
    let proof = store.cluster_membership_proof().await?;
    let bodies = store
        .playlist_records()
        .await?
        .iter()
        .map(|record| record.decode(&proof))
        .collect::<anyhow::Result<Vec<_>>>()?;
    assert!(bodies.iter().any(|body| body.parents.is_empty()));
    assert!(bodies.iter().any(|body| !body.parents.is_empty()));
    db.execute_batch("DELETE FROM playlist_records; DELETE FROM cluster_enrollment_grants; DELETE FROM cluster_trust;")?;
    let signer = Identity::from_secret(&root.path().join("key"), KEY)?;
    for body in bodies {
        let added = if body.parents.is_empty() {
            store
                .import_playlists(&signer, body.cluster, vec![body.document])
                .await?
        } else {
            let expected = BTreeMap::from([(body.document.id.clone(), body.parents)]);
            store
                .reconcile_playlists(&signer, body.cluster, vec![body.document], expected)
                .await?
        };
        assert_eq!(added, 1);
    }
    let after = tables(&database)?;
    // Signatures are deterministic, so renamed or added fields change these bytes.
    // The earlier release rejects unknown fields.
    for name in [
        "playlist_records",
        "cluster_enrollment_grants",
        "cluster_trust",
    ] {
        assert_eq!(before[name], after[name], "table {name}");
    }
    Ok(())
}

fn document(
    id: &str,
    name: &str,
    kind: &str,
    parent: Option<&str>,
    items: Vec<Value>,
) -> anyhow::Result<syncstr_headless::playlists::Document> {
    Ok(serde_json::from_value(
        json!({"id":format!("{SOURCE}:{id}"),"sourceLibrary":SOURCE,"sourcePlaylist":id,
        "sourceFingerprint":"a".repeat(64),"name":name,"kind":kind,"parent":parent.map(|id| format!("{SOURCE}:{id}")),
        "definition":if kind == "folder" { json!({}) } else { json!({"rule":"fixture"}) },"items":items}),
    )?)
}

fn item(index: usize, source: &str, reference: Option<(&str, &str)>) -> Value {
    json!({"id":format!("row-{index}"),"sourceTrack":source,"title":"Fixture row",
        "artist":if source == "17" { None } else { Some("Fixture Artist") },
        "album":if source == "17" { None } else { Some("Fixture Album") },
        "trackId":reference.map(|r| r.0),"sha256":reference.map(|r| r.1)})
}

#[tokio::test]
#[ignore = "writes a new stored library; see headless/README.md"]
async fn write_stored_library() -> anyhow::Result<()> {
    let output = std::path::PathBuf::from(std::env::var("STORED_LIBRARY_OUTPUT")?);
    std::fs::create_dir(&output)?;
    let root = tempfile::tempdir()?;
    let signer = Identity::from_secret(&root.path().join("key"), KEY)?;
    let store = Store::open(root.path())?;
    let cluster = store.create_cluster(signer.id().to_string()).await?.id;
    let (hashes, loose) = add_tracks(&store).await?;
    record_choices(&store, &loose).await?;
    add_playlists(&store, &signer, cluster, &hashes).await?;
    drop(store);
    let (served, catalog) = serve(&root.path().join("node.sqlite")).await?;
    let mut gzip = flate2::write::GzEncoder::new(
        std::fs::File::create(output.join("node.sqlite.gz"))?,
        flate2::Compression::best(),
    );
    gzip.write_all(&std::fs::read(served.path().join("node.sqlite"))?)?;
    gzip.finish()?;
    let mut json = serde_json::to_vec_pretty(&catalog)?;
    json.push(b'\n');
    std::fs::write(output.join("catalog.json"), json)?;
    Ok(())
}

async fn add_tracks(store: &Store) -> anyhow::Result<(Vec<String>, String)> {
    let release = "d8728360-6550-4f8a-a84b-108632bb41dc";
    let mut hashes = Vec::new();
    let mut loose = String::new();
    let tracks = [
        // First album ID for a shared release, with full metadata.
        (
            "夜の音楽",
            Some(("Night Album", "night-a", 1, 1)),
            Some(release),
            Some("Night Album"),
            Some(IDS[0]),
            true,
        ),
        // Second album ID joins the first through the release.
        (
            "Fixture song",
            Some(("Night Album", "night-b", 1, 2)),
            Some(release),
            Some("Night Album"),
            Some(IDS[1]),
            false,
        ),
        // First disc establishes the shared parent folder.
        (
            "Fixture song",
            Some(("Two Discs", "discs-a", 1, 1)),
            None,
            Some("Two Discs/Disc 1"),
            Some(IDS[2]),
            false,
        ),
        // Second disc joins through folder evidence and distinct disc numbers.
        (
            "Fixture song",
            Some(("Two Discs", "discs-b", 2, 1)),
            None,
            Some("Two Discs/Disc 2"),
            Some(IDS[3]),
            false,
        ),
        // Loose track covers absent optional descriptive metadata.
        ("Fixture song", None, None, None, None, false),
        // Separate album exercises hiding.
        (
            "Fixture song",
            Some(("Hidden Album", "hidden", 1, 1)),
            None,
            None,
            None,
            false,
        ),
    ];
    for (index, (title, album, release, folder, migrated, full_metadata)) in
        tracks.into_iter().enumerate()
    {
        let bytes = format!("fictional audio {index}").into_bytes();
        let mut entry: Entry = serde_json::from_value(json!({"track":{
            "id":migrated.unwrap_or("fixture-local"),"title":title,
            "suffix":"wav","size":bytes.len(),"addedAt":1700000000000_i64},"sha256":hex::encode(Sha256::digest(&bytes))}))?;
        if let Some((album, id, disc, number)) = album {
            entry.track.album = Some(album.into());
            entry.track.album_id = Some(id.into());
            entry.track.artist = Some("Fixture Artist".into());
            entry.track.disc_number = Some(disc);
            entry.track.track = Some(number);
            entry.imported_album = Some(serde_json::from_value(
                json!({"title":album,"artist":"Fixture Artist","albumArtist":"Fixture Ensemble",
                "compilationValues":["1","true"],"release":release.map(|value| json!({"source":"musicbrainz-release","value":value})),
                "tagValues":{"MUSICBRAINZ_ALBUMID":release.into_iter().collect::<Vec<_>>()}}),
            )?);
        }
        if full_metadata {
            entry.track.cover_art = Some("fixture-cover".into());
            entry.track.duration = Some(123.75);
            entry.artwork = Some(include_bytes!("../fixtures/red.jpg").to_vec());
        }
        let mut file = store.stage().await?;
        file.write_all(&bytes)?;
        let saved = if let Some(folder) = folder {
            let mut organization = Organization::default();
            organization.import(&entry);
            let track = &mut organization.tracks[0];
            track.import_context = Some(syncstr_headless::membership::ImportContext {
                source_id: SOURCE.into(),
                folder: folder.into(),
            });
            if full_metadata {
                track.folder_evidence = Some("Night Album".into());
            }
            store
                .commit_organized(entry, file, false, Some(organization))
                .await?
        } else {
            store.commit(entry, file, false).await?
        };
        if album.is_none() {
            loose = saved.track.id.clone();
        }
        hashes.push(saved.sha256);
    }
    Ok((hashes, loose))
}

async fn record_choices(store: &Store, loose: &str) -> anyhow::Result<()> {
    for image in [
        include_bytes!("../fixtures/red.jpg").as_slice(),
        include_bytes!("../fixtures/blue.jpg").as_slice(),
    ] {
        assert_eq!(
            store
                .choose_album_artwork("night-a".into(), Some(image.to_vec()))
                .await?,
            Some(true)
        );
    }
    let mut organization = store.catalog().await?.organization;
    organization.set_hidden("hidden", true)?;
    for (id, subject, kind, value) in [
        ("fixture-membership", loose, "membership", "night-a"),
        (
            "fixture-classification",
            "night-a",
            "classification",
            "true",
        ),
    ] {
        organization
            .choices
            .push(syncstr_headless::organization::Choice {
                id: id.into(),
                subject: subject.into(),
                kind: kind.into(),
                value: Some(value.into()),
                parents: vec![],
            });
    }
    store.merge_organization(organization).await?;
    let organization = store.catalog().await?.organization;
    assert!(!organization.aliases.is_empty());
    assert!(
        organization
            .automatic_aliases
            .as_ref()
            .is_some_and(|a| !a.is_empty())
    );
    assert!(
        organization
            .track_aliases
            .as_ref()
            .is_some_and(|a| !a.is_empty())
    );
    assert!(organization.is_hidden("hidden"));
    assert!(
        organization
            .choices
            .iter()
            .any(|c| c.kind == "artwork" && !c.parents.is_empty())
    );
    assert_eq!(
        organization.album_id_for_track(loose)?,
        Some(organization.canonical("night-a")?.into())
    );
    Ok(())
}

async fn add_playlists(
    store: &Store,
    signer: &Identity,
    cluster: String,
    hashes: &[String],
) -> anyhow::Result<()> {
    let repeats = vec![
        item(0, "00000000000000A1", Some((IDS[0], &hashes[0]))),
        item(1, "00000000000000B2", Some((IDS[1], &hashes[1]))),
        item(2, "00000000000000A1", Some((IDS[0], &hashes[0]))),
        item(3, "00000000000000A1", None),
        item(4, "00000000000000E5", None),
        item(5, "17", None),
    ];
    let snapshot = document(
        "reconciled",
        "Reconciled",
        "snapshot",
        None,
        vec![
            item(0, "00000000000000C3", None),
            item(1, "00000000000000D4", None),
        ],
    )?;
    for document in [
        document("folder", "Fixture folder", "folder", None, vec![])?,
        document("inner", "Inner folder", "folder", Some("folder"), vec![])?,
        document("repeats", "Repeats", "manual", Some("inner"), repeats)?,
        snapshot.clone(),
    ] {
        assert_eq!(
            store
                .import_playlists(signer, cluster.clone(), vec![document])
                .await?,
            1
        );
    }
    let projected = syncstr_headless::playlists::project(
        &store.playlist_records().await?,
        &store.cluster_membership_proof().await?,
    )?;
    let expected = BTreeMap::from([(
        snapshot.id.clone(),
        projected[&snapshot.id].revisions.clone(),
    )]);
    let mut snapshot = snapshot;
    snapshot.items[0].track_id = Some(IDS[2].into());
    snapshot.items[0].sha256 = Some(hashes[2].clone());
    assert_eq!(
        store
            .reconcile_playlists(signer, cluster, vec![snapshot], expected)
            .await?,
        1
    );
    Ok(())
}
