use crate::model::Track;
use std::collections::{HashMap, HashSet};

#[derive(serde::Deserialize, serde::Serialize)]
pub struct Catalog {
    pub id: String,
    pub name: String,
    pub marker: String,
    pub entries: Vec<Entry>,
    organization: Organization,
    playlists: Vec<Playlist>,
    #[serde(default, rename = "conflictedPlaylists")]
    conflicted_playlists: HashSet<String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
pub struct Entry {
    pub track: Metadata,
    pub sha256: String,
}

#[derive(serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Metadata {
    pub id: String,
    title: String,
    artist: Option<String>,
    album: Option<String>,
    album_id: Option<String>,
    pub suffix: String,
    pub size: u64,
    duration: Option<f64>,
    disc_number: Option<i64>,
    track: Option<i64>,
    added_at: Option<i64>,
}

#[derive(serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct Organization {
    aliases: HashMap<String, String>,
    #[serde(default)]
    automatic_aliases: HashMap<String, String>,
    #[serde(default)]
    track_aliases: HashMap<String, String>,
    choices: Vec<Choice>,
    tracks: Vec<Membership>,
    #[serde(default)]
    albums: Vec<AlbumTitle>,
    artwork: Option<Artwork>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct AlbumTitle {
    id: String,
    title: String,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Artwork {
    candidates: Vec<Candidate>,
    #[serde(default)]
    preferred: HashMap<String, String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Candidate {
    id: String,
    track: String,
    asset: String,
    source: String,
    context: String,
    parents: Vec<String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Imported {
    #[serde(rename = "albumArtist")]
    artist: Option<String>,
    #[serde(rename = "tagValues")]
    tags: Option<HashMap<String, Vec<String>>>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Membership {
    imported: Option<Imported>,
    #[serde(rename = "discNumber")]
    disc_number: Option<i64>,
    #[serde(rename = "trackNumber")]
    track_number: Option<i64>,
    id: String,
    #[serde(rename = "importedAlbumID")]
    album: String,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Choice {
    id: String,
    kind: String,
    subject: String,
    value: Option<String>,
    parents: Vec<String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Playlist {
    id: String,
    name: String,
    kind: String,
    items: Vec<Item>,
    parent: Option<String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct Item {
    id: String,
    title: String,
    artist: Option<String>,
    album: Option<String>,
    track_id: Option<String>,
    sha256: Option<String>,
}

impl Organization {
    fn resolve<'a>(&'a self, id: &'a str, album: bool) -> anyhow::Result<&'a str> {
        let mut current = id;
        let mut visited = HashSet::new();
        while let Some(next) = if album {
            self.aliases
                .get(current)
                .or_else(|| self.automatic_aliases.get(current))
        } else {
            self.track_aliases.get(current)
        } {
            anyhow::ensure!(
                visited.insert(current),
                crate::i18n::strings().catalog_alias_cycle
            );
            current = next;
        }
        Ok(current)
    }

    fn covers(&self, albums: &HashMap<&str, &str>) -> anyhow::Result<HashMap<String, String>> {
        let mut covers = HashMap::new();
        let Some(images) = &self.artwork else {
            return Ok(covers);
        };
        let retired: HashSet<_> = images.candidates.iter().flat_map(|c| &c.parents).collect();
        let records: HashMap<_, _> = self.tracks.iter().map(|t| (t.id.as_str(), t)).collect();
        let mut ranked = Vec::new();
        for c in images
            .candidates
            .iter()
            .filter(|c| !retired.contains(&c.id))
        {
            let track = self.resolve(&c.track, false)?;
            let Some(album) = albums.get(track) else {
                continue;
            };
            let record = records.get(track);
            let source = ["embedded", "folder", "music", "legacy"]
                .iter()
                .position(|&s| s == c.source)
                .unwrap_or(4);
            let key = format!("{}:{track}{}:{}", track.len(), c.source.len(), c.source);
            let preferred = images.preferred.get(&key).or_else(|| {
                images
                    .preferred
                    .get(&format!("{key}{}:{}", c.context.len(), c.context))
            });
            let rank = (
                source,
                record.and_then(|t| t.disc_number).unwrap_or(1),
                record.and_then(|t| t.track_number).unwrap_or(i64::MAX),
                track,
                preferred != Some(&c.asset),
                &c.context,
                &c.id,
            );
            ranked.push((rank, *album, &c.asset));
        }
        ranked.sort_unstable();
        for (_, album, asset) in ranked {
            covers
                .entry(album.to_owned())
                .or_insert_with(|| asset.clone());
        }
        Ok(covers)
    }
}

pub fn valid_hash(hash: &str) -> bool {
    hash.len() == 64
        && hash
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

fn clean(s: &str) -> String {
    s.trim().replace(['\r', '\n'], " ")
}

impl Catalog {
    pub fn etag(&self) -> String {
        format!("W/\"{}.{}\"", self.id, self.marker)
    }

    pub fn rows(&self) -> anyhow::Result<super::Library> {
        use super::{Album, PlaylistView};
        anyhow::ensure!(
            !self.id.is_empty() && !self.marker.is_empty(),
            crate::i18n::strings().catalog_identity_missing
        );
        let org = &self.organization;
        let retired: HashSet<_> = org.choices.iter().flat_map(|c| &c.parents).collect();
        let mut hidden = HashSet::new();
        let mut overrides = HashMap::new();
        let mut manual = HashMap::new();
        for c in org.choices.iter().filter(|c| !retired.contains(&c.id)) {
            match c.kind.as_str() {
                "visibility" if c.value.as_deref() == Some("true") => {
                    hidden.insert(org.resolve(&c.subject, true)?);
                }
                "membership" => {
                    let album = c
                        .value
                        .as_deref()
                        .map(|id| org.resolve(id, true))
                        .transpose()?;
                    overrides
                        .entry(org.resolve(&c.subject, false)?)
                        .or_insert_with(HashSet::new)
                        .insert(album);
                }
                "artwork" => {
                    manual
                        .entry(org.resolve(&c.subject, true)?)
                        .or_insert_with(HashSet::new)
                        .insert(c.value.as_deref());
                }
                _ => {}
            }
        }
        let titles: HashMap<_, _> = org
            .albums
            .iter()
            .map(|a| (a.id.as_str(), a.title.as_str()))
            .collect();
        let records: HashMap<_, _> = org.tracks.iter().map(|t| (t.id.as_str(), t)).collect();
        let mut membership = HashMap::new();
        let mut groups = HashMap::new();
        let mut ids = HashSet::new();
        for entry in &self.entries {
            let meta = &entry.track;
            anyhow::ensure!(
                !meta.id.is_empty()
                    && !meta.title.trim().is_empty()
                    && ids.insert(&meta.id)
                    && (1..=20 * 1024 * 1024 * 1024).contains(&meta.size)
                    && matches!(
                        meta.suffix.as_str(),
                        "mp3" | "m4a" | "aac" | "flac" | "wav" | "aiff" | "aif" | "alac"
                    )
                    && valid_hash(&entry.sha256),
                crate::i18n::strings().catalog_invalid_track
            );
            let canonical = org.resolve(&meta.id, false)?;
            let album = overrides
                .get(canonical)
                .filter(|set| set.len() == 1)
                .and_then(|set| set.iter().next().copied().flatten())
                .or_else(|| records.get(canonical).map(|r| r.album.as_str()))
                .or(meta.album_id.as_deref())
                .or(meta.album.as_deref())
                .unwrap_or("");
            let album = org.resolve(album, true)?;
            membership.insert(canonical, album);
            groups
                .entry(album)
                .or_insert_with(Vec::new)
                .push((canonical, entry));
        }
        let covers = org.covers(&membership)?;
        let mut index = HashMap::new();
        let mut rows = Vec::new();
        let mut lyrics = HashMap::new();
        let mut albums = Vec::new();
        let mut artists = HashSet::new();
        for (id, mut entries) in groups {
            entries.sort_by_key(|(_, entry)| {
                let t = &entry.track;
                (
                    t.disc_number.unwrap_or(1),
                    t.track.unwrap_or(0),
                    &t.title,
                    &t.id,
                )
            });
            let title = clean(
                titles
                    .get(id)
                    .copied()
                    .or(entries[0].1.track.album.as_deref())
                    .filter(|s| !s.is_empty())
                    .unwrap_or(crate::i18n::strings().unknown_album),
            );
            let hidden = hidden.contains(id);
            let cover = manual
                .get(id)
                .filter(|set| set.len() == 1)
                .and_then(|set| set.iter().next().copied().flatten())
                .map(str::to_owned)
                .or_else(|| covers.get(id).cloned())
                .filter(|h| valid_hash(h));
            let added = entries.iter().filter_map(|(_, e)| e.track.added_at).max();
            let mut credits = Vec::new();
            let mut year = None;
            let explicit = entries
                .iter()
                .map(|(canonical, _)| {
                    records
                        .get(canonical)
                        .and_then(|r| r.imported.as_ref())
                        .and_then(|i| i.artist.as_deref())
                        .filter(|s| {
                            !s.trim().is_empty() && !s.eq_ignore_ascii_case("various artists")
                        })
                })
                .collect::<Option<HashSet<_>>>()
                .filter(|names| names.len() == 1)
                .and_then(|names| names.into_iter().next().map(clean));
            let mut tracks = Vec::new();
            for (canonical, entry) in entries {
                let t = &entry.track;
                if let Some(tags) = records
                    .get(canonical)
                    .and_then(|r| r.imported.as_ref())
                    .and_then(|i| i.tags.as_ref())
                {
                    let tag = |key: &str| tags.get(key).and_then(|v| v.first());
                    year = year.or_else(|| {
                        ["RELEASEDATE", "DATE", "YEAR"]
                            .iter()
                            .find_map(|k| super::year(tag(k)?))
                    });
                    if let Some(text) = tag("LYRICS").or_else(|| tag("UNSYNCEDLYRICS")) {
                        lyrics.insert(t.id.clone(), text.clone());
                    }
                }
                let name = clean(&t.title);
                let artist = clean(
                    t.artist
                        .as_deref()
                        .filter(|s| !s.is_empty())
                        .unwrap_or(crate::i18n::strings().unknown_artist),
                );
                if !credits.contains(&artist) {
                    credits.push(artist.clone())
                }
                let track = Track {
                    id: t.id.clone(),
                    logical_id: t.id.clone(),
                    hash: Some(entry.sha256.clone()),
                    search_title: name.to_lowercase(),
                    title: name,
                    artist,
                    album: title.clone(),
                    cover: cover.clone(),
                    number: t.track,
                    seconds: t.duration.map(|s| s.round() as u64),
                    available: true,
                };
                // The host serves audio by hash, but local pins retain the original entry ID.
                index.insert((canonical, entry.sha256.as_str()), track.clone());
                if !hidden {
                    artists.insert(track.artist.clone());
                    rows.push(track.clone());
                }
                tracks.push(track);
            }
            let multiple = explicit.is_none() && credits.len() > 1;
            let artist =
                explicit.unwrap_or_else(|| credits.join(crate::i18n::strings().artist_separator));
            let detail_artist = if multiple {
                "V.A.".into()
            } else {
                artist.clone()
            };
            if !hidden && detail_artist != "V.A." {
                artists.insert(detail_artist.clone());
            }
            albums.push(Album {
                year,
                id: id.to_owned(),
                title,
                artist,
                detail_artist,
                added,
                hidden,
                tracks: tracks.into(),
            });
        }
        albums.sort_by(|a, b| {
            natord::compare_ignore_case(&a.title, &b.title)
                .then_with(|| natord::compare_ignore_case(&a.artist, &b.artist))
                .then(a.id.cmp(&b.id))
        });
        rows.sort_unstable_by(|a, b| a.title.cmp(&b.title).then(a.id.cmp(&b.id)));
        let mut artists: Vec<_> = artists.into_iter().collect();
        artists.sort_by(|a, b| natord::compare_ignore_case(a, b).then(a.cmp(b)));
        let mut playlists = Vec::new();
        for list in &self.playlists {
            let conflicted = self.conflicted_playlists.contains(&list.id);
            let mut tracks = Vec::new();
            for item in &list.items {
                let id = org.resolve(item.track_id.as_deref().unwrap_or_default(), false)?;
                let resolved = item
                    .sha256
                    .as_deref()
                    .and_then(|hash| index.get(&(id, hash)));
                let title = clean(&item.title);
                tracks.push(Track {
                    id: format!("{}:{}", list.id, item.id),
                    logical_id: resolved.map_or(id, |t| t.logical_id.as_str()).to_owned(),
                    hash: item.sha256.clone(),
                    search_title: title.to_lowercase(),
                    title,
                    artist: item
                        .artist
                        .clone()
                        .or_else(|| resolved.map(|t| t.artist.clone()))
                        .unwrap_or_default(),
                    album: item
                        .album
                        .clone()
                        .or_else(|| resolved.map(|t| t.album.clone()))
                        .unwrap_or_default(),
                    seconds: resolved.and_then(|t| t.seconds),
                    number: None,
                    cover: resolved.and_then(|t| t.cover.clone()),
                    available: resolved.is_some() && !conflicted,
                });
            }
            playlists.push(PlaylistView {
                id: list.id.clone(),
                name: clean(&list.name),
                folder: list.kind == "folder",
                parent: list.parent.clone(),
                conflicted,
                tracks: tracks.into(),
            });
        }
        playlists.sort_by(|a, b| {
            b.folder
                .cmp(&a.folder)
                .then(a.name.cmp(&b.name))
                .then(a.id.cmp(&b.id))
        });
        Ok(super::Library {
            lyrics,
            id: self.id.clone(),
            tracks: rows.into(),
            albums,
            artists,
            playlists,
        })
    }
}
