use super::{Album, Event, Library};
use crate::model::Track;
use lofty::file::{AudioFile as _, TaggedFileExt as _};
use lofty::tag::{Accessor as _, ItemKey};
use sha2::Digest as _;
use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};

pub(super) struct Folder {
    pub path: PathBuf,
    pub id: String,
    pub files: HashMap<String, PathBuf>,
    pub covers: HashMap<String, PathBuf>,
}

fn path_id(path: &Path) -> String {
    format!(
        "local-{:x}",
        sha2::Sha256::digest(path.as_os_str().as_encoded_bytes())
    )
}

pub(super) fn name(path: &Path) -> String {
    path.file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned()
}

#[derive(Default)]
struct Group {
    tracks: Vec<(u32, Track)>,
    year: Option<u16>,
    added: Option<i64>,
    cover: Option<String>,
}

pub(super) async fn scan(
    path: PathBuf,
    root: &Path,
    events: &async_channel::Sender<Event>,
    ticket: u64,
) -> anyhow::Result<(Folder, Library)> {
    use std::os::windows::fs::MetadataExt as _;
    let label = name(&path);
    let progress = |done, total| {
        let _ = events.try_send(Event::ScanProgress(ticket, label.clone(), done, total));
    };
    progress(0, 0);
    let mut dirs = vec![path.clone()];
    let mut files = vec![];
    while let Some(dir) = dirs.pop() {
        let entries = match std::fs::read_dir(&dir) {
            Ok(entries) => entries,
            Err(_) if dir != path => continue,
            Err(e) => anyhow::bail!((crate::i18n::strings().folder_open_failed)(
                &label,
                &e.to_string()
            )),
        };
        for entry in entries.flatten() {
            tokio::task::yield_now().await;
            let Ok(meta) = entry.metadata() else { continue };
            // Avoid walking back into the tree through junctions and symlinks.
            if meta.file_attributes() & 0x400 != 0 {
                continue;
            }
            let file = entry.path();
            if meta.is_dir() {
                dirs.push(file);
            } else if meta.is_file()
                && file.extension().and_then(|s| s.to_str()).is_some_and(|s| {
                    matches!(
                        s.to_ascii_lowercase().as_str(),
                        "mp3"
                            | "m4a"
                            | "aac"
                            | "flac"
                            | "wav"
                            | "aiff"
                            | "aif"
                            | "alac"
                            | "ogg"
                            | "opus"
                    )
                })
            {
                files.push(file);
            }
        }
    }
    files.sort_by(|a, b| natord::compare_ignore_case(&a.to_string_lossy(), &b.to_string_lossy()));
    let mut folder = Folder {
        id: path_id(&path),
        path,
        files: HashMap::new(),
        covers: HashMap::new(),
    };
    let mut groups = HashMap::<(String, String, Option<PathBuf>), Group>::new();
    let mut artists = BTreeSet::new();
    let total = files.len();
    for (i, file) in files.into_iter().enumerate() {
        if i % (total / 100).max(1) == 0 {
            progress(i, total);
        }
        tokio::task::yield_now().await;
        let Ok(media) = lofty::probe::Probe::open(&file).and_then(|probe| {
            probe
                .guess_file_type()?
                .options(
                    lofty::config::ParseOptions::new()
                        .parsing_mode(lofty::config::ParsingMode::BestAttempt),
                )
                .read()
        }) else {
            continue;
        };
        let value = |key| {
            media
                .tags()
                .iter()
                .find_map(|tag| tag.get_string(key).map(str::trim).filter(|v| !v.is_empty()))
        };
        let parent = file.parent().unwrap();
        let title = value(ItemKey::TrackTitle)
            .map(str::to_owned)
            .unwrap_or_else(|| file.file_stem().unwrap().to_string_lossy().into_owned());
        let album = value(ItemKey::AlbumTitle);
        let album_title = album.map(str::to_owned).unwrap_or_else(|| name(parent));
        let artist = value(ItemKey::TrackArtist)
            .or_else(|| value(ItemKey::AlbumArtist))
            .unwrap_or(crate::i18n::strings().unknown_artist);
        let album_artist = value(ItemKey::AlbumArtist).unwrap_or(artist);
        artists.insert(artist.to_owned());
        artists.insert(album_artist.to_owned());
        let group = groups
            .entry((
                album_title.clone(),
                album_artist.to_owned(),
                album.is_none().then(|| parent.to_owned()),
            ))
            .or_default();
        if group.year.is_none() {
            group.year = [ItemKey::ReleaseDate, ItemKey::RecordingDate, ItemKey::Year]
                .into_iter()
                .find_map(|k| super::year(value(k)?));
        }
        if let Some(modified) = file
            .metadata()
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        {
            group.added = group.added.max(Some(modified.as_millis() as i64));
        }
        if group.cover.is_none() {
            if let Some(pic) = media.tags().iter().flat_map(|t| t.pictures()).next() {
                let key = format!("art-{:x}", sha2::Sha256::digest(pic.data()));
                let dest = root.join(&key);
                if dest.is_file() || std::fs::write(&dest, pic.data()).is_ok() {
                    folder.covers.insert(key.clone(), dest);
                    group.cover = Some(key);
                }
            } else if let Some(cover) = ["cover.jpg", "folder.jpg", "cover.png", "folder.png"]
                .iter()
                .map(|s| parent.join(s))
                .find(|p| p.is_file())
            {
                let key = path_id(&cover);
                folder.covers.insert(key.clone(), cover);
                group.cover = Some(key);
            }
        }
        let id = path_id(&file);
        let disc = media.tags().iter().find_map(|t| t.disk()).unwrap_or(1);
        let number = media.tags().iter().find_map(|t| t.track()).map(i64::from);
        let seconds = media.properties().duration().as_secs();
        group.tracks.push((
            disc,
            Track {
                logical_id: id.clone(),
                id: id.clone(),
                hash: None,
                search_title: title.to_lowercase(),
                title,
                artist: artist.to_owned(),
                album: album_title,
                available: true,
                number,
                seconds: (seconds > 0).then_some(seconds),
                cover: None,
            },
        ));
        folder.files.insert(id, file);
    }
    progress(total, total);
    let mut albums = vec![];
    for ((title, artist, parent), mut group) in groups {
        group
            .tracks
            .sort_by_key(|(disc, t)| (*disc, t.number.unwrap_or(i64::MAX)));
        let tracks = group
            .tracks
            .into_iter()
            .map(|(_, mut t)| {
                t.cover = group.cover.clone();
                t
            })
            .collect();
        albums.push(Album {
            id: format!(
                "{artist}\0{title}\0{}",
                parent.as_deref().map(path_id).unwrap_or_default()
            ),
            title,
            detail_artist: artist.clone(),
            artist,
            year: group.year,
            tracks,
            added: group.added,
            hidden: false,
        });
    }
    albums.sort_by(|a, b| {
        natord::compare_ignore_case(&a.title, &b.title).then_with(|| a.artist.cmp(&b.artist))
    });
    let tracks = albums
        .iter()
        .flat_map(|a| a.tracks.iter().cloned())
        .collect();
    let library = Library {
        id: folder.id.clone(),
        albums,
        tracks,
        artists: artists.into_iter().collect(),
        ..Library::default()
    };
    Ok((folder, library))
}
