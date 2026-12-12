use crate::backend::{Command, Event, SaveJob, audio, host};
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
        let _ = events.try_send(Event::Listening(saved.listening()?));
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
        if let Command::Listening(id, state) = command {
            if let Some(profile) = &worker.profile
                && profile.snapshot.catalog.id == id
                && let Err(e) = profile.store_listening(&state)
            {
                let _ = worker.events.try_send(Event::Message(format!(
                    "お気に入りと履歴を保存できません。{e}"
                )));
            }
            continue;
        }
        let checking = matches!(command, Command::Check(_) | Command::Connect(..));
        let playing = matches!(command, Command::Play(_));
        let connecting = matches!(command, Command::Connect(..) | Command::Refresh);
        let local = matches!(command, Command::Discard(_) | Command::Remove(_));
        let _ = worker.events.try_send(Event::Busy(ticket, true));
        let result = runtime.block_on(async {
            tokio::select! {
                biased;
                _ = changes.wait_for(|value| *value != ticket), if !local => None,
                result = worker.handle(command, ticket) => Some(result),
            }
        });
        if let Some(profile) = &worker.profile {
            let _ = worker.events.try_send(Event::Saves(profile.saves.clone()));
        }
        if let Some(result) = result {
            if connecting && result.is_ok() && worker.profile.is_some() {
                let _ = worker.events.try_send(Event::Online(true));
            }
            if let Err(error) = result {
                if error.is::<reqwest::Error>() && !checking {
                    let _ = worker.events.try_send(Event::Online(false));
                }
                let reason = reason(&error);
                let event = if playing {
                    Event::Failed(ticket, reason)
                } else {
                    Event::Message(reason)
                };
                let _ = worker.events.try_send(event);
            }
        }
        let _ = worker.events.try_send(Event::Busy(ticket, false));
    }
    Ok(())
}

fn reason(error: &anyhow::Error) -> String {
    if let Some(e) = error.downcast_ref::<reqwest::Error>() {
        if e.is_timeout() {
            "ホストからの応答がタイムアウトしました。".into()
        } else {
            "ホストに接続できません。ネットワークとTailscaleを確認してください。".into()
        }
    } else {
        error.to_string()
    }
}

impl Worker {
    async fn save(&mut self, job: SaveJob, automatic: bool) -> anyhow::Result<()> {
        let Some(profile) = &mut self.profile else {
            return Ok(());
        };
        let mut saves = profile.saves.clone();
        saves.pending.extend(
            job.pins
                .iter()
                .filter(|p| !saves.saved.contains(*p))
                .cloned(),
        );
        profile.update_saves(saves)?;
        let cellular =
            windows::Networking::Connectivity::NetworkInformation::GetInternetConnectionProfile()
                .and_then(|p| p.IsWwanConnectionProfile())
                .unwrap_or(false);
        let waiting = automatic && cellular;
        let _ = self.events.try_send(Event::Cellular(waiting));
        if waiting {
            return Ok(());
        }
        let mut failed = 0;
        for pin in job.pins.iter() {
            if profile.saves.saved.contains(pin) {
                continue;
            }
            let _ = self
                .events
                .try_send(Event::Saving(job.clone(), pin.clone()));
            if let Err(error) = profile.save(&self.client, pin.clone()).await {
                let mut saves = profile.saves.clone();
                saves.failures.insert(pin.0.clone(), reason(&error));
                profile.update_saves(saves)?;
                failed += 1;
                if error.is::<reqwest::Error>() {
                    let _ = self.events.try_send(Event::Online(false));
                    break;
                }
            }
            let _ = self.events.try_send(Event::Saves(profile.saves.clone()));
        }
        anyhow::ensure!(
            failed == 0,
            "{failed}曲の保存に失敗しました。曲のメニューで理由を確認できます。"
        );
        Ok(())
    }

    async fn handle(&mut self, command: Command, ticket: u64) -> anyhow::Result<()> {
        match command {
            Command::Check(input) => {
                let origin = host::origin(&input)?;
                let info = host::inspect(&self.client, &origin).await?;
                let _ = self.events.try_send(Event::Confirm(origin, info));
                Ok(())
            }
            Command::Connect(origin, id) => {
                self.update(&origin, &id, false).await?;
                Ok(())
            }
            Command::Refresh => {
                let Some(profile) = &self.profile else {
                    return Ok(());
                };
                let origin = profile.snapshot.origin.clone();
                let id = profile.snapshot.catalog.id.clone();
                self.update(&origin, &id, true).await?;
                let pins = &self.profile.as_ref().unwrap().saves.pending;
                if !pins.is_empty() {
                    self.save(
                        SaveJob {
                            scope: "未完了の曲",
                            pins: pins.iter().cloned().collect(),
                        },
                        true,
                    )
                    .await?;
                }
                Ok(())
            }
            Command::Play(track) => {
                let profile = self
                    .profile
                    .as_mut()
                    .ok_or_else(|| anyhow::anyhow!("ホストに接続してください"))?;
                anyhow::ensure!(track.available, "この音源は利用できません");
                let pin = track.pin();
                let asset = profile.prepare_playback(&self.client, &pin).await?;
                self.audio.send(audio::Command::Play {
                    asset: asset.clone(),
                    generation: ticket,
                })?;
                let (year, lyrics) = super::tags(&asset);
                let _ = self.events.try_send(Event::Lyrics(ticket, lyrics));
                if let Some(year) = year
                    && profile.saves.years.get(&pin.1) != Some(&year)
                {
                    let mut saves = profile.saves.clone();
                    saves.years.insert(pin.1, year);
                    if let Err(error) = profile.update_saves(saves) {
                        let _ = self.events.try_send(Event::Message(error.to_string()));
                    }
                }
                if let Err(error) = profile.trim_cache(Some(&asset)) {
                    let _ = self.events.try_send(Event::Message(error.to_string()));
                }
                Ok(())
            }
            Command::Save(job) => self.save(job, false).await,
            Command::Discard(job) => {
                if let Some(profile) = &mut self.profile {
                    let mut saves = profile.saves.clone();
                    for pin in job.pins.iter() {
                        saves.pending.remove(pin);
                        saves.failures.remove(&pin.0);
                    }
                    profile.update_saves(saves)?;
                }
                Ok(())
            }
            Command::Remove(job) => {
                if let Some(profile) = &mut self.profile {
                    for pin in job.pins.iter() {
                        if profile.saves.saved.contains(pin) {
                            profile.remove(pin.clone())?;
                        }
                    }
                }
                Ok(())
            }
            Command::Shutdown | Command::Artwork(_) | Command::Listening(..) => unreachable!(),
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
        let changed = self
            .profile
            .as_ref()
            .is_none_or(|p| p.snapshot.catalog.id != id);
        let listening = changed.then(|| profile.listening()).transpose()?;
        profile.commit(&self.root)?;
        if changed {
            let _ = self.audio.send(audio::Command::Stop);
        }
        let _ = self.events.try_send(Event::Library(
            rows,
            origin.to_owned(),
            profile.snapshot.catalog.name.clone(),
        ));
        let _ = self.events.try_send(Event::Saves(profile.saves.clone()));
        if let Some(listening) = listening {
            let _ = self.events.try_send(Event::Listening(listening));
        }
        self.profile = Some(profile);
        Ok(())
    }
}
