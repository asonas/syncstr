mod audio;
pub(crate) mod catalog;
pub mod configuration;
pub(crate) mod host;
mod local;
pub use host::Info;
#[cfg(test)]
mod tests;
mod worker;

pub fn year(value: &str) -> Option<u16> {
    value
        .trim()
        .get(..4)?
        .parse()
        .ok()
        .filter(|year| *year >= 1000)
}

pub fn tags(path: &std::path::Path) -> (Option<u16>, Option<String>) {
    use lofty::file::TaggedFileExt as _;
    use lofty::tag::ItemKey;
    let Ok(file) = lofty::probe::Probe::open(path).and_then(|probe| {
        probe
            .options(
                lofty::config::ParseOptions::new()
                    .read_properties(false)
                    .read_cover_art(false)
                    .parsing_mode(lofty::config::ParsingMode::BestAttempt),
            )
            .read()
    }) else {
        return (None, None);
    };
    let tag = |key| file.tags().iter().find_map(|t| t.get_string(key));
    let date = [ItemKey::ReleaseDate, ItemKey::RecordingDate, ItemKey::Year]
        .iter()
        .find_map(|key| year(tag(*key)?));
    let lyrics = tag(ItemKey::Lyrics)
        .or_else(|| tag(ItemKey::UnsyncLyrics))
        .map(str::to_owned);
    (date, lyrics)
}

#[derive(Clone)]
pub struct SaveJob {
    pub scope: SaveScope,
    pub pins: Arc<[crate::profile::Pin]>,
}

impl SaveJob {
    pub fn new(scope: SaveScope, tracks: &[Track]) -> Self {
        let mut seen = std::collections::HashSet::new();
        Self {
            scope,
            pins: tracks
                .iter()
                .filter(|t| t.available)
                .map(Track::pin)
                .filter(|p| seen.insert(p.clone()))
                .collect(),
        }
    }
}

pub enum Command {
    Scan(std::path::PathBuf),
    Check(String),
    Artwork(String),
    Save(SaveJob),
    Discard(SaveJob),
    Remove(SaveJob),
    Listening(String, crate::profile::Listening),
    Connect(String, String),
    Refresh,
    Play(Track),
    Shutdown,
}

use crate::i18n::SaveScope;
use crate::model::Track;
use std::sync::Arc;
pub struct Album {
    pub year: Option<u16>,
    pub id: String,
    pub title: String,
    pub artist: String,
    pub detail_artist: String,
    pub hidden: bool,
    pub added: Option<i64>,
    pub tracks: Arc<[Track]>,
}
pub struct PlaylistView {
    pub id: String,
    pub name: String,
    pub folder: bool,
    pub parent: Option<String>,
    pub conflicted: bool,
    pub tracks: Arc<[Track]>,
}
#[derive(Default)]
pub struct Library {
    pub lyrics: std::collections::HashMap<String, String>,
    pub id: String,
    pub tracks: Arc<[Track]>,
    pub albums: Vec<Album>,
    pub artists: Vec<String>,
    pub playlists: Vec<PlaylistView>,
}

pub enum Event {
    Library(Library, String, String),
    Saves(crate::profile::Saves),
    Artwork(String, Option<std::path::PathBuf>),
    Listening(crate::profile::Listening),
    Saving(SaveJob, crate::profile::Pin),
    Cellular(bool),
    Online(bool),
    Lyrics(u64, Option<String>),
    Failed(u64, String),
    Ended(u64),
    ScanProgress(u64, String, usize, usize),
    ScanEmpty(u64, String),
    Confirm(u64, String, Info),
    Unavailable(String),
    Busy(u64, bool),
    Message(String),
    Playback {
        key: u64,
        playing: bool,
        seconds: f64,
        duration: f64,
    },
}

type Commands = std::sync::mpsc::Sender<(Command, u64)>;
type Generation = tokio::sync::watch::Sender<u64>;

struct Running {
    commands: Commands,
    generation: Generation,
    join: std::thread::JoinHandle<()>,
}
static RUNNING: std::sync::Mutex<Vec<Running>> = std::sync::Mutex::new(Vec::new());

pub struct Service {
    commands: Commands,
    pub events: async_channel::Receiver<Event>,
    generation: Generation,
    audio: std::sync::mpsc::Sender<audio::Command>,
}

impl Service {
    pub fn start(config: configuration::Config) -> Self {
        let (commands, receive) = std::sync::mpsc::channel();
        let (events, responses) = async_channel::unbounded();
        let (generation, changes) = tokio::sync::watch::channel(0);
        let (audio, audio_join) = audio::start(events.clone(), changes.clone(), config.muted);
        let audio_sender = audio.clone();
        let initial = config.host.map(Command::Check).unwrap_or(Command::Refresh);
        let _ = commands.send((initial, 0));
        let join = std::thread::spawn(move || {
            let result = worker::run(
                config.root,
                receive,
                events.clone(),
                audio_sender.clone(),
                changes,
            );
            if let Err(error) = result {
                let _ = events.try_send(Event::Unavailable(error.to_string()));
            }
            let _ = audio_sender.send(audio::Command::Shutdown);
            let _ = audio_join.join();
        });
        RUNNING.lock().expect("worker registry").push(Running {
            commands: commands.clone(),
            generation: generation.clone(),
            join,
        });
        Self {
            commands,
            events: responses,
            generation,
            audio,
        }
    }

    pub fn send(&self, command: Command) {
        let _ = self.commands.send((command, *self.generation.borrow()));
    }
    pub fn cancel(&self) {
        self.generation.send_modify(|value| *value += 1);
    }
    pub fn ticket(&self) -> u64 {
        *self.generation.borrow()
    }
    pub fn play(&self, track: Track) -> u64 {
        self.cancel();
        self.stop();
        self.send(Command::Play(track));
        self.ticket()
    }
    pub fn volume(&self, volume: f64) {
        let _ = self.audio.send(audio::Command::Volume(volume));
    }
    pub fn pause(&self) {
        let _ = self.audio.send(audio::Command::Pause);
    }
    pub fn seek(&self, seconds: f64) {
        let _ = self.audio.send(audio::Command::Seek(seconds));
    }
    pub fn resume(&self) {
        let _ = self.audio.send(audio::Command::Resume);
    }
    pub fn stop(&self) {
        let _ = self.audio.send(audio::Command::Stop);
    }
}
impl Drop for Service {
    fn drop(&mut self) {
        self.cancel();
        self.stop();
        self.send(Command::Shutdown);
    }
}

pub fn shutdown_all() {
    for worker in RUNNING.lock().expect("worker registry").iter() {
        worker.generation.send_modify(|value| *value += 1);
        let _ = worker.commands.send((Command::Shutdown, 0));
    }
}
pub fn drain_workers() {
    shutdown_all();
    for worker in RUNNING.lock().expect("worker registry").drain(..) {
        let _ = worker.join.join();
    }
}
