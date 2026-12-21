use crate::backend::{
    catalog::{Catalog, Entry},
    host,
};
use sha2::Digest as _;
use std::path::{Path, PathBuf};

#[derive(serde::Serialize, serde::Deserialize)]
pub struct Snapshot {
    pub origin: String,
    pub catalog: Catalog,
}

pub type Pin = (String, String);

#[derive(Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct Listening {
    pub favorites: std::collections::BTreeSet<String>,
    pub recent: Vec<String>,
}

impl Listening {
    pub fn played(&mut self, id: &str) {
        self.recent.retain(|t| t != id);
        self.recent.insert(0, id.to_owned());
    }
}

#[derive(Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct Saves {
    #[serde(default)]
    pub failures: std::collections::BTreeMap<String, String>,
    #[serde(default)]
    pub years: std::collections::BTreeMap<String, u16>,
    pub saved: std::collections::BTreeSet<(String, String)>,
    pub pending: std::collections::BTreeSet<(String, String)>,
}

pub struct Profile {
    pub snapshot: Snapshot,
    pub saves: Saves,
    root: PathBuf,
}

pub(crate) fn write_json(path: &Path, value: &impl serde::Serialize) -> anyhow::Result<()> {
    let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
    use std::io::Write as _;
    let mut writer = std::io::BufWriter::new(&mut file);
    serde_json::to_writer(&mut writer, value)?;
    writer.flush()?;
    drop(writer);
    file.as_file().sync_all()?;
    file.persist(path)?;
    Ok(())
}

pub(crate) fn read_json<T: serde::de::DeserializeOwned>(path: &Path) -> anyhow::Result<Option<T>> {
    match std::fs::read(path) {
        Ok(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

impl Profile {
    pub fn load(base: &Path) -> anyhow::Result<Option<Self>> {
        let Some(snapshot) = read_json(&base.join("catalog.json"))? else {
            return Ok(None);
        };
        Self::open(base, snapshot).map(Some)
    }

    pub fn open(base: &Path, snapshot: Snapshot) -> anyhow::Result<Self> {
        anyhow::ensure!(
            host::origin(&snapshot.origin)? == snapshot.origin,
            crate::i18n::strings().stored_address_invalid
        );
        let key = sha2::Sha256::digest(snapshot.catalog.id.as_bytes());
        let root = base.join(format!("{key:x}"));
        std::fs::create_dir_all(root.join("audio"))?;
        let saves = read_json(&root.join("saves.json"))?.unwrap_or_default();
        Ok(Self {
            snapshot,
            root,
            saves,
        })
    }

    pub fn listening(&self) -> anyhow::Result<Listening> {
        Ok(read_json(&self.root.join("listening.json"))?.unwrap_or_default())
    }

    pub fn store_listening(&self, value: &Listening) -> anyhow::Result<()> {
        write_json(&self.root.join("listening.json"), value)
    }

    pub fn commit(&self, base: &Path) -> anyhow::Result<()> {
        write_json(&base.join("catalog.json"), &self.snapshot)
    }

    pub fn entry(&self, id: &str, hash: &str) -> anyhow::Result<&Entry> {
        self.snapshot
            .catalog
            .entries
            .iter()
            .find(|e| e.track.id == id && e.sha256 == hash)
            .ok_or_else(|| anyhow::anyhow!(crate::i18n::strings().version_unavailable))
    }

    fn object(&self, entry: &Entry) -> PathBuf {
        self.root
            .join("audio")
            .join(format!("{}.{}", entry.sha256, entry.track.suffix))
    }

    pub async fn acquire(
        &self,
        client: &reqwest::Client,
        entry: &Entry,
    ) -> anyhow::Result<PathBuf> {
        let path = self.object(entry);
        if path.exists() {
            let mut file = std::fs::File::open(&path)?;
            let mut digest = sha2::Sha256::new();
            if file.metadata()?.len() == entry.track.size
                && std::io::copy(&mut file, &mut digest)? == entry.track.size
                && format!("{:x}", digest.finalize()) == entry.sha256
            {
                return Ok(path);
            }
        }
        host::audio(client, &self.snapshot.origin, entry, &path).await?;
        Ok(path)
    }

    pub async fn prepare_playback(
        &mut self,
        client: &reqwest::Client,
        pin: &Pin,
    ) -> anyhow::Result<PathBuf> {
        let entry = self.entry(&pin.0, &pin.1)?;
        let result = self.acquire(client, entry).await;
        if result.is_err() && self.saves.saved.contains(pin) {
            // Verification and recovery both failed. Keep the user's request for the next refresh.
            let mut saves = self.saves.clone();
            saves.saved.remove(pin);
            saves.pending.insert(pin.clone());
            saves.failures.insert(
                pin.0.clone(),
                crate::i18n::strings().saved_copy_unverified.into(),
            );
            self.update_saves(saves)?;
        }
        result
    }

    // The 10 GiB playback budget excludes explicitly saved tracks, even across catalog changes.
    pub fn trim_cache(&self, playing: Option<&Path>) -> anyhow::Result<()> {
        let protected: std::collections::HashSet<_> = self
            .saves
            .saved
            .iter()
            .map(|(_, hash)| hash.as_str())
            .collect();
        let mut files = Vec::new();
        let mut total = 0;
        for file in std::fs::read_dir(self.root.join("audio"))? {
            let file = file?;
            let path = file.path();
            if !file.file_type()?.is_file()
                || Some(path.as_path()) == playing
                || path
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .is_some_and(|s| protected.contains(s))
            {
                continue;
            }
            let metadata = file.metadata()?;
            total += metadata.len();
            files.push((metadata.modified()?, metadata.len(), path));
        }
        files.sort_unstable();
        for (_, size, path) in files {
            if total <= 10 * 1024 * 1024 * 1024 {
                break;
            }
            if std::fs::remove_file(path).is_ok() {
                total -= size;
            }
        }
        Ok(())
    }

    pub fn update_saves(&mut self, saves: Saves) -> anyhow::Result<()> {
        write_json(&self.root.join("saves.json"), &saves)?;
        self.saves = saves;
        Ok(())
    }

    pub async fn save(
        &mut self,
        client: &reqwest::Client,
        pin: (String, String),
    ) -> anyhow::Result<()> {
        self.entry(&pin.0, &pin.1)?;
        let mut saves = self.saves.clone();
        if !saves.saved.contains(&pin) && saves.pending.insert(pin.clone()) {
            self.update_saves(saves)?;
        }
        let asset = self.acquire(client, self.entry(&pin.0, &pin.1)?).await?;
        let mut saves = self.saves.clone();
        if let Some(year) = crate::backend::tags(&asset).0 {
            saves.years.insert(pin.1.clone(), year);
        }
        saves.failures.remove(&pin.0);
        saves.pending.remove(&pin);
        saves.saved.insert(pin);
        self.update_saves(saves)
    }

    pub fn remove(&mut self, pin: (String, String)) -> anyhow::Result<()> {
        let path = self.object(self.entry(&pin.0, &pin.1)?);
        let mut saves = self.saves.clone();
        saves.failures.remove(&pin.0);
        let was_saved = saves.saved.remove(&pin);
        saves.pending.remove(&pin);
        let shared = saves.saved.iter().any(|(_, hash)| hash == &pin.1);
        self.update_saves(saves)?;
        if was_saved && !shared && path.exists() {
            std::fs::remove_file(path)?;
        }
        Ok(())
    }
}
