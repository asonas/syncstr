struct Inner {
    connection: std::sync::Mutex<rusqlite::Connection>,
    root: std::path::PathBuf,
    host_id: uuid::Uuid,
    _lock: crate::node_lock::NodeLock,
}

#[derive(Clone)]
pub struct Store(std::sync::Arc<crate::store::Inner>);

impl crate::store::Store {
    pub fn open(root: &std::path::Path) -> anyhow::Result<Self> {
        crate::platform_fs::create_private_dir(root)?;
        let root = crate::platform_fs::absolute_directory(root)?;
        let lock = crate::platform_fs::private_file_options()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(root.join("node.lock"))?;
        let lock = crate::node_lock::NodeLock::acquire(lock)
            .map_err(|error| anyhow::anyhow!("data directory is already in use: {error}"))?;
        for name in ["objects", "staging"] {
            crate::platform_fs::create_private_dir(&root.join(name)).or_else(|error| {
                if error.kind() == std::io::ErrorKind::AlreadyExists {
                    Ok(())
                } else {
                    Err(error)
                }
            })?;
        }
        let mut connection = rusqlite::Connection::open(root.join("node.sqlite"))?;
        connection.busy_timeout(std::time::Duration::from_secs(5))?;
        let version: i64 = connection.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        anyhow::ensure!(
            (0..=4).contains(&version),
            "unsupported catalog schema {version}"
        );
        let transaction = connection.transaction()?;
        transaction.execute_batch("CREATE TABLE IF NOT EXISTS library (singleton INTEGER PRIMARY KEY CHECK(singleton = 1), id TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS tracks (id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, suffix TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(sha256, suffix));
            CREATE TABLE IF NOT EXISTS organization (singleton INTEGER PRIMARY KEY CHECK(singleton = 1), payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS artwork_assets (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            PRAGMA user_version = 4;")?;
        let stored: Option<Vec<u8>> = {
            use rusqlite::OptionalExtension as _;
            transaction
                .query_row(
                    "SELECT payload FROM organization WHERE singleton = 1",
                    [],
                    |row| row.get(0),
                )
                .optional()?
        };
        let mut organization = if stored.is_some() {
            crate::store::read_organization(&transaction)?
        } else {
            crate::organization::Organization::default()
        };
        {
            let mut statement = transaction.prepare("SELECT payload FROM tracks ORDER BY id")?;
            for row in statement.query_map([], |row| row.get::<_, Vec<u8>>(0))? {
                let entry: crate::model::Entry = serde_json::from_slice(&row?)?;
                if stored.is_none() {
                    organization.import(&entry);
                }
                // The embedded image can differ from an existing display candidate.
                register_entry_artwork(&transaction, &entry)?;
                import_entry_artwork(&mut organization, &entry);
            }
        }
        organization.repair_membership()?;
        transaction.execute(
            "INSERT OR IGNORE INTO organization VALUES (1, ?)",
            [serde_json::to_vec(
                &crate::organization::Organization::default(),
            )?],
        )?;
        crate::store::write_organization(&transaction, &organization)?;
        transaction.execute(
            "INSERT OR IGNORE INTO library VALUES (1, ?)",
            [uuid::Uuid::new_v4().to_string()],
        )?;
        transaction.execute_batch("CREATE TABLE IF NOT EXISTS host_identity (singleton INTEGER PRIMARY KEY CHECK(singleton = 1), id TEXT NOT NULL)")?;
        transaction.execute(
            "INSERT OR IGNORE INTO host_identity VALUES (1, ?)",
            [uuid::Uuid::new_v4().to_string()],
        )?;
        let host_id = transaction
            .query_row(
                "SELECT id FROM host_identity WHERE singleton = 1",
                [],
                |row| row.get::<_, String>(0),
            )?
            .parse()?;
        crate::cluster::migrate(&transaction)?;
        #[cfg(feature = "p2p")]
        crate::enrollment::migrate(&transaction)?;
        #[cfg(feature = "p2p")]
        crate::cluster_changes::migrate(&transaction)?;
        #[cfg(feature = "p2p")]
        crate::cluster_replica::migrate(&transaction)?;
        #[cfg(feature = "p2p")]
        crate::playlists::migrate(&transaction)?;
        transaction.commit()?;
        // The exclusive directory lock excludes uploads while abandoned staging files are removed.
        for file in std::fs::read_dir(root.join("staging"))? {
            let file = file?;
            if file.file_type()?.is_file()
                && file.file_name().to_string_lossy().starts_with("upload-")
            {
                std::fs::remove_file(file.path())?;
            }
        }
        Ok(Self(std::sync::Arc::new(crate::store::Inner {
            connection: std::sync::Mutex::new(connection),
            root,
            host_id,
            _lock: lock,
        })))
    }

    pub(crate) async fn run<T: Send + 'static>(
        &self,
        action: impl FnOnce(&mut rusqlite::Connection, &std::path::Path) -> anyhow::Result<T>
        + Send
        + 'static,
    ) -> anyhow::Result<T> {
        let store = self.clone();
        tokio::task::spawn_blocking(move || {
            let mut connection = store
                .0
                .connection
                .lock()
                .map_err(|_| anyhow::anyhow!("catalog lock poisoned"))?;
            action(&mut connection, &store.0.root)
        })
        .await?
    }

    pub(crate) fn host_id(&self) -> uuid::Uuid {
        self.0.host_id
    }

    pub async fn stage(&self) -> anyhow::Result<tempfile::NamedTempFile> {
        self.run(|_, root| {
            Ok(tempfile::Builder::new()
                .prefix("upload-")
                .tempfile_in(root.join("staging"))?)
        })
        .await
    }

    pub async fn catalog(&self) -> anyhow::Result<crate::model::Catalog> {
        self.run(|connection, _| read_catalog(connection)).await
    }

    pub async fn get(&self, id: String) -> anyhow::Result<Option<crate::model::Entry>> {
        self.run(move |connection, _| {
            use rusqlite::OptionalExtension as _;
            let data: Option<Vec<u8>> = connection
                .query_row("SELECT payload FROM tracks WHERE id = ?", [id], |row| {
                    row.get(0)
                })
                .optional()?;
            data.map(|bytes| Ok(serde_json::from_slice(&bytes)?))
                .transpose()
        })
        .await
    }

    pub fn path(&self, entry: &crate::model::Entry) -> std::path::PathBuf {
        self.0
            .root
            .join("objects")
            .join(format!("{}.{}", entry.sha256, entry.track.suffix))
    }

    pub async fn commit(
        &self,
        entry: crate::model::Entry,
        temporary: tempfile::NamedTempFile,
        update_metadata: bool,
    ) -> anyhow::Result<crate::model::Entry> {
        self.commit_organized(entry, temporary, update_metadata, None)
            .await
    }

    pub async fn merge_organization(
        &self,
        incoming: crate::organization::Organization,
    ) -> anyhow::Result<()> {
        self.run(move |connection, _| {
            let transaction = connection.transaction()?;
            let mut organization = crate::store::read_organization(&transaction)?;
            organization.merge(&incoming)?;
            crate::store::write_organization(&transaction, &organization)?;
            transaction.commit()?;
            Ok(())
        })
        .await
    }

    /// Records a listener's cover for an album, or returns it to automatic selection with `None`.
    /// Returns `None` for an unknown album and `Some(false)` when nothing changed.
    pub async fn choose_album_artwork(
        &self,
        album: String,
        image: Option<Vec<u8>>,
    ) -> anyhow::Result<Option<bool>> {
        use sha2::Digest as _;
        let asset = image
            .as_deref()
            .map(|bytes| {
                anyhow::ensure!(crate::artwork::bounded_jpeg(bytes), "invalid image asset");
                Ok(hex::encode(sha2::Sha256::digest(bytes)))
            })
            .transpose()?;
        self.run(move |connection, _| {
            let transaction = connection.transaction()?;
            // Loading and validating every stored image here would hold the lock catalog reads wait on.
            let mut metadata = organization_metadata(&transaction)?;
            if let Some(id) = &asset {
                metadata
                    .artwork
                    .get_or_insert_with(Default::default)
                    .assets
                    .entry(id.clone())
                    .or_default();
            }
            let changed = metadata.choose_artwork(&album, asset.as_deref())?;
            if changed == Some(true) {
                if let (Some(id), Some(bytes)) = (&asset, &image) {
                    insert_artwork_asset(&transaction, id, bytes)?;
                }
                transaction.execute(
                    "UPDATE organization SET payload = ? WHERE singleton = 1",
                    [serde_json::to_vec(&metadata)?],
                )?;
                transaction.commit()?;
            }
            Ok(changed)
        })
        .await
    }

    pub async fn commit_organized(
        &self,
        entry: crate::model::Entry,
        temporary: tempfile::NamedTempFile,
        update_metadata: bool,
        incoming: Option<crate::organization::Organization>,
    ) -> anyhow::Result<crate::model::Entry> {
        self.commit_entry(entry, temporary, update_metadata, incoming, false)
            .await
    }

    pub(crate) async fn commit_upload(
        &self,
        entry: crate::model::Entry,
        temporary: tempfile::NamedTempFile,
    ) -> anyhow::Result<crate::model::Entry> {
        self.commit_entry(entry, temporary, false, None, true).await
    }

    async fn commit_entry(
        &self,
        mut entry: crate::model::Entry,
        temporary: tempfile::NamedTempFile,
        update_metadata: bool,
        incoming: Option<crate::organization::Organization>,
        create_legacy_candidate: bool,
    ) -> anyhow::Result<crate::model::Entry> {
        self.run(move |connection, root| {
            use rusqlite::OptionalExtension as _;
            let transaction = connection.transaction()?;
            let mut organization = crate::store::read_organization(&transaction)?;
            let original_id = entry.track.id.clone();
            if create_legacy_candidate {
                // A repeated upload keeps the stored metadata but can supply a different image.
                register_entry_artwork(&transaction, &entry)?;
            }
            if let Some(incoming) = &incoming { organization.merge(incoming)?; }
            let previous: Option<Vec<u8>> = transaction
                .query_row(
                    "SELECT payload FROM tracks WHERE sha256 = ? AND suffix = ?",
                    [&entry.sha256, &entry.track.suffix],
                    |row| row.get(0),
                )
                .optional()?;
            if let Some(previous) = previous {
                let previous: crate::model::Entry = serde_json::from_slice(&previous)?;
                if update_metadata {
                    entry.track.added_at = previous.track.added_at;
                    entry.track.id = previous.track.id;
                    entry.track.cover_art = entry.artwork.as_ref().map(|_| entry.track.id.clone());
                } else {
                    entry = previous;
                }
            } else {
                entry.track.added_at = Some(crate::model::addition_time());
                entry.track.id = uuid::Uuid::new_v4().to_string();
                entry.track.cover_art = entry.artwork.as_ref().map(|_| entry.track.id.clone());
            }
            if original_id != entry.track.id && organization.tracks.iter().any(|t| t.id == original_id) {
                organization.track_aliases.get_or_insert_with(Default::default).insert(entry.track.id.clone(), original_id);
            } else { organization.import(&entry); }
            if create_legacy_candidate {
                import_entry_artwork(&mut organization, &entry);
            } else {
                register_entry_artwork(&transaction, &entry)?;
            }
            crate::store::write_organization(&transaction, &organization)?;
            let destination = root
                .join("objects")
                .join(format!("{}.{}", entry.sha256, entry.track.suffix));
            crate::platform_fs::persist_replace(temporary, &destination)?;
            crate::platform_fs::sync_directory(&root.join("objects"))?;
            transaction.execute(
                "INSERT INTO tracks VALUES (?, ?, ?, ?) ON CONFLICT(sha256, suffix) DO UPDATE SET payload = excluded.payload",
                rusqlite::params![
                    entry.track.id,
                    entry.sha256,
                    entry.track.suffix,
                    serde_json::to_vec(&entry)?
                ],
            )?;
            let library: String = transaction.query_row("SELECT id FROM library WHERE singleton = 1", [], |row| row.get(0))?;
            crate::cluster::index_entry(&transaction, &library, None, &entry)?;
            transaction.commit()?;
            Ok(entry)
        })
        .await
    }
}

pub(crate) fn payloads(db: &rusqlite::Connection, sql: &str) -> rusqlite::Result<Vec<Vec<u8>>> {
    db.prepare(sql)?.query_map([], |row| row.get(0))?.collect()
}

pub(crate) fn decode_rows<T: serde::de::DeserializeOwned>(
    rows: Vec<Vec<u8>>,
) -> anyhow::Result<Vec<T>> {
    rows.into_iter()
        .map(|row| Ok(serde_json::from_slice(&row)?))
        .collect()
}

fn read_catalog(connection: &rusqlite::Connection) -> anyhow::Result<crate::model::Catalog> {
    let id = connection.query_row("SELECT id FROM library WHERE singleton = 1", [], |row| {
        row.get(0)
    })?;
    let mut statement = connection.prepare("SELECT payload FROM tracks ORDER BY id")?;
    let rows = statement.query_map([], |row| row.get::<_, Vec<u8>>(0))?;
    let entries = rows
        .map(|data| Ok(serde_json::from_slice(&data?)?))
        .collect::<anyhow::Result<Vec<_>>>()?;
    Ok(crate::model::Catalog {
        id,
        name: "Syncstr".to_owned(),
        entries,
        organization: read_organization(connection)?,
    })
}

pub(crate) fn organization_metadata(
    connection: &rusqlite::Connection,
) -> anyhow::Result<crate::organization::Organization> {
    let payload: Vec<u8> = connection.query_row(
        "SELECT payload FROM organization WHERE singleton = 1",
        [],
        |row| row.get(0),
    )?;
    Ok(serde_json::from_slice(&payload)?)
}

pub(crate) fn read_organization(
    connection: &rusqlite::Connection,
) -> anyhow::Result<crate::organization::Organization> {
    let mut organization = organization_metadata(connection)?;
    if let Some(artwork) = &mut organization.artwork {
        use rusqlite::OptionalExtension as _;
        let mut statement =
            connection.prepare("SELECT payload FROM artwork_assets WHERE id = ?")?;
        for (id, bytes) in &mut artwork.assets {
            if let Some(payload) = statement.query_row([id], |row| row.get(0)).optional()? {
                *bytes = payload;
            }
        }
    }
    organization.validate()?;
    Ok(organization)
}

fn embedded_jpeg(entry: &crate::model::Entry) -> Option<&[u8]> {
    entry
        .artwork
        .as_deref()
        .filter(|b| b.len() <= 512 * 1024 && crate::artwork::bounded_jpeg(b))
}

fn insert_artwork_asset(
    connection: &rusqlite::Connection,
    id: &str,
    bytes: &[u8],
) -> rusqlite::Result<()> {
    connection.execute(
        "INSERT OR IGNORE INTO artwork_assets VALUES (?, ?)",
        (id, bytes),
    )?;
    Ok(())
}

pub(crate) fn register_entry_artwork(
    connection: &rusqlite::Connection,
    entry: &crate::model::Entry,
) -> rusqlite::Result<()> {
    use sha2::Digest as _;
    if let Some(bytes) = embedded_jpeg(entry) {
        insert_artwork_asset(connection, &hex::encode(sha2::Sha256::digest(bytes)), bytes)?;
    }
    Ok(())
}

fn import_entry_artwork(
    organization: &mut crate::organization::Organization,
    entry: &crate::model::Entry,
) {
    use sha2::Digest as _;
    let track = organization.canonical_track(&entry.track.id);
    if !organization.tracks.iter().any(|t| t.id == track) {
        return;
    }
    let Some(bytes) = embedded_jpeg(entry) else {
        return;
    };
    let artwork = organization.artwork.get_or_insert_with(Default::default);
    if artwork.candidates.iter().any(|c| c.track == track) {
        return;
    }
    let asset = hex::encode(sha2::Sha256::digest(bytes));
    artwork.assets.insert(asset.clone(), bytes.to_vec());
    artwork.candidates.push(crate::artwork::Candidate {
        id: uuid::Uuid::new_v4().to_string(),
        track,
        source: "legacy".into(),
        context: entry.sha256.clone(),
        asset,
        parents: vec![],
    });
}

pub(crate) fn register_organization_assets(
    connection: &rusqlite::Connection,
    organization: &crate::organization::Organization,
) -> rusqlite::Result<()> {
    if let Some(artwork) = &organization.artwork {
        for (id, bytes) in &artwork.assets {
            insert_artwork_asset(connection, id, bytes)?;
        }
    }
    Ok(())
}

fn write_organization(
    connection: &rusqlite::Connection,
    organization: &crate::organization::Organization,
) -> anyhow::Result<()> {
    organization.validate()?;
    register_organization_assets(connection, organization)?;
    let mut metadata = organization.clone();
    if let Some(artwork) = &mut metadata.artwork {
        for bytes in artwork.assets.values_mut() {
            bytes.clear();
        }
    }
    connection.execute(
        "UPDATE organization SET payload = ? WHERE singleton = 1",
        [serde_json::to_vec(&metadata)?],
    )?;
    Ok(())
}
