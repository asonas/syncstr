use crate::backend::{Action, Command, Event, audio, host};
use crate::profile::{Profile, Snapshot};

struct Worker {
    root: std::path::PathBuf,
    client: reqwest::Client,
    profile: Option<Profile>,
    events: async_channel::Sender<Event>,
    audio: std::sync::mpsc::Sender<audio::Command>,
}

pub fn run(
    root: std::path::PathBuf,
    commands: std::sync::mpsc::Receiver<(Command, u64)>,
    events: async_channel::Sender<Event>,
    audio: std::sync::mpsc::Sender<audio::Command>,
    mut changes: tokio::sync::watch::Receiver<u64>,
) -> anyhow::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    let root = root.join("host-v1");
    std::fs::create_dir_all(&root)?;
    let lock = std::fs::File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(root.join("profile.lock"))?;
    fs2::FileExt::try_lock_exclusive(&lock)
        .map_err(|_| anyhow::anyhow!("This profile is already open."))?;
    let profile = Profile::load(&root)?;
    if let Some(saved) = &profile {
        let snapshot = &saved.snapshot;
        let _ = events.try_send(Event::Library(
            snapshot.catalog.rows()?,
            snapshot.origin.clone(),
            snapshot.catalog.name.clone(),
        ));
        let _ = events.try_send(Event::Saves(saved.saves.clone()));
        let _ = events.try_send(Event::Message("前回のライブラリを表示しています".into()));
    }
    let mut worker = Worker {
        root,
        client: host::client().build()?,
        profile,
        events,
        audio,
    };
    for (command, ticket) in commands {
        if matches!(command, Command::Shutdown) {
            break;
        }
        if let Command::Artwork(hash) = command {
            if let Some(profile) = &worker.profile {
                let address = profile.snapshot.origin.clone();
                let client = worker.client.clone();
                let events = worker.events.clone();
                let root = worker.root.clone();
                runtime.spawn(async move {
                    let path = host::artwork(&client, &address, &root, &hash).await.ok();
                    let _ = events.try_send(Event::Artwork(hash, path));
                });
            }
            continue;
        }
        let _ = worker.events.try_send(Event::Busy(true));
        let saves = matches!(
            command,
            Command::Track(Action::Save | Action::Remove, _)
                | Command::SaveAll(_)
                | Command::Refresh
        );
        let result = runtime.block_on(async {
            tokio::select! {
                biased;
                _ = changes.wait_for(|value| *value != ticket) => Err(anyhow::anyhow!("キャンセルしました")),
                result = worker.handle(command, ticket) => result,
            }
        });
        if saves && let Some(profile) = &worker.profile {
            let _ = worker.events.try_send(Event::Saves(profile.saves.clone()));
        }
        let message = match result {
            Ok(message) => message,
            Err(error) if error.is::<reqwest::Error>() => {
                "ホストに接続できません。アドレスとTailscaleの接続を確認してください。".into()
            }
            Err(error) => error.to_string(),
        };
        let _ = worker.events.try_send(Event::Message(message));
        let _ = worker.events.try_send(Event::Busy(false));
    }
    Ok(())
}

impl Worker {
    async fn handle(&mut self, command: Command, ticket: u64) -> anyhow::Result<String> {
        match command {
            Command::Check(input) => {
                let origin = host::origin(&input)?;
                let info = host::inspect(&self.client, &origin).await?;
                let _ = self.events.try_send(Event::Confirm(origin, info));
                Ok(String::new())
            }
            Command::Connect(origin, id) => {
                self.update(&origin, &id, false).await?;
                Ok(String::new())
            }
            Command::Refresh => {
                let Some(profile) = &self.profile else {
                    return Ok(String::new());
                };
                let origin = profile.snapshot.origin.clone();
                let id = profile.snapshot.catalog.id.clone();
                self.update(&origin, &id, true).await?;
                let profile = self.profile.as_mut().unwrap();
                let mut failed = 0;
                for pin in profile.saves.pending.clone() {
                    if profile.save(&self.client, pin).await.is_err() {
                        failed += 1;
                    }
                }
                anyhow::ensure!(
                    failed == 0,
                    "{failed} saves still pending. Refresh to retry."
                );
                Ok(String::new())
            }
            Command::Track(action, track) => {
                let profile = self
                    .profile
                    .as_mut()
                    .ok_or_else(|| anyhow::anyhow!("Connect to a host first."))?;
                anyhow::ensure!(track.available, "This version is unavailable.");
                let pin = (
                    track.logical_id.clone(),
                    track.hash.clone().unwrap_or_default(),
                );
                match action {
                    Action::Play => {
                        let entry = profile.entry(&pin.0, &pin.1)?;
                        let asset = profile.acquire(&self.client, entry).await?;
                        self.audio.send(audio::Command::Play {
                            key: track.id,
                            asset: asset.clone(),
                            generation: ticket,
                        })?;
                        profile.trim_cache(Some(&asset))?;
                        Ok(String::new())
                    }
                    Action::Save => {
                        profile.save(&self.client, pin).await?;
                        Ok(String::new())
                    }
                    Action::Remove => {
                        profile.remove(pin)?;
                        Ok(String::new())
                    }
                }
            }
            Command::SaveAll(tracks) => {
                let profile = self
                    .profile
                    .as_mut()
                    .ok_or_else(|| anyhow::anyhow!("ライブラリに接続してください"))?;
                let mut pins = std::collections::BTreeSet::new();
                for t in tracks.iter().filter(|t| t.available) {
                    let pin = (t.logical_id.clone(), t.hash.clone().unwrap_or_default());
                    if !profile.saves.saved.contains(&pin) {
                        pins.insert(pin);
                    }
                }
                let total = pins.len();
                for (i, pin) in pins.into_iter().enumerate() {
                    let _ = self
                        .events
                        .try_send(Event::Message(format!("保存中  {} / {total}", i + 1)));
                    profile.save(&self.client, pin).await?;
                    let _ = self.events.try_send(Event::Saves(profile.saves.clone()));
                }
                Ok(String::new())
            }
            Command::Shutdown | Command::Artwork(_) => unreachable!(),
        }
    }

    async fn update(&mut self, origin: &str, id: &str, refresh: bool) -> anyhow::Result<()> {
        let cached = self
            .profile
            .as_ref()
            .filter(|_| refresh)
            .map(|p| &p.snapshot.catalog);
        let Some(catalog) = host::catalog(&self.client, origin, id, cached).await? else {
            return Ok(());
        };
        let rows = catalog.rows()?;
        let profile = Profile::open(
            &self.root,
            Snapshot {
                origin: origin.to_owned(),
                catalog,
            },
        )?;
        profile.commit(&self.root)?;
        if self
            .profile
            .as_ref()
            .is_some_and(|p| p.snapshot.catalog.id != id)
        {
            let _ = self.audio.send(audio::Command::Stop);
        }
        let _ = self.events.try_send(Event::Library(
            rows,
            origin.to_owned(),
            profile.snapshot.catalog.name.clone(),
        ));
        let _ = self.events.try_send(Event::Saves(profile.saves.clone()));
        self.profile = Some(profile);
        Ok(())
    }
}
