mod actions;
mod browse;
mod onboarding;
mod player;
mod queue;
mod shell;

use crate::{
    backend::{Command, Event, Library, SaveJob, Service},
    model::Track,
    profile::Saves,
    text_input::SearchInput,
    ui::{Down, First, Last, PageDown, PageUp, PreviousTab, Tab, Up},
};
use gpui::{
    AnyElement, Context, Entity, FocusHandle, FontWeight, ListAlignment, ListOffset, ListState,
    Role, SharedString, Subscription, Window, WindowAppearance, div, prelude::*, px, relative, rgb,
    svg, uniform_list,
};
use onboarding::Setup;
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
};

#[derive(Clone, PartialEq, Default)]
enum Page {
    #[default]
    Home,
    Recent,
    Saved,
    Favorites,
    History,
    Albums,
    Artists,
    Songs,
    Hidden,
    Playlist(String),
    Album(String),
    Now,
    Settings,
}
impl Page {
    fn search(&self) -> &'static str {
        let t = crate::i18n::strings();
        match self {
            Self::Home => t.search_library,
            Self::Artists => t.search_artists,
            Self::Recent | Self::Saved | Self::Albums | Self::Hidden => t.search_albums,
            Self::Now => t.search_queue,
            _ => t.search_tracks,
        }
    }
}

enum Row {
    Caption(String),
    Grid(Vec<usize>),
    ArtistAlbum(usize),
    ArtistLink(usize),
    RecentHeader,
    Lyrics,
    Detail,
    Track(usize),
    Footer,
}
#[derive(Clone, Copy, Default)]
struct Palette {
    surface: u32,
    sidebar: u32,
    control: u32,
    text: u32,
    secondary: u32,
    accent: u32,
    border: u32,
}

impl Palette {
    fn for_window(window: &Window) -> Self {
        if matches!(
            window.appearance(),
            WindowAppearance::Dark | WindowAppearance::VibrantDark
        ) {
            Self {
                surface: 0x242527,
                sidebar: 0x121214,
                control: 0x45464d,
                text: 0xffffff,
                secondary: 0xaaabb4,
                accent: 0x6398ff,
                border: 0x45464d,
            }
        } else {
            Self {
                surface: 0xffffff,
                sidebar: 0xf5f6f8,
                control: 0xedeff3,
                text: 0x202126,
                secondary: 0x5c6069,
                accent: 0x2a65d1,
                border: 0xe0e3e9,
            }
        }
    }
}
const BLUE: u32 = 0x1253ff;
const SIDE: f32 = 208.;

fn icon(name: &'static str, size: f32, color: u32) -> gpui::Svg {
    svg()
        .path(name)
        .size(px(size))
        .text_color(rgb(color))
        .flex_none()
}
fn button(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
) -> gpui::Stateful<gpui::Div> {
    div()
        .id(id)
        .role(Role::Button)
        .aria_label(label)
        .tab_stop(true)
        .tab_index(0)
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .rounded_md()
        .focus_visible(|s| s.border_1().border_color(rgb(0x5286ff)))
}
fn time(seconds: u64) -> String {
    format!("{}:{:02}", seconds / 60, seconds % 60)
}

#[derive(Default)]
enum Playback {
    #[default]
    Stopped,
    Preparing,
    Playing,
    Paused,
    Failed(String),
}
impl Playback {
    fn label(&self) -> &'static str {
        let t = crate::i18n::strings();
        match self {
            Self::Stopped => t.state_stopped,
            Self::Preparing => t.state_preparing,
            Self::Playing => t.state_playing,
            Self::Paused => t.state_paused,
            Self::Failed(_) => t.state_failed,
        }
    }
}

pub struct Reader {
    service: Service,
    address: Entity<SearchInput>,
    search: Entity<SearchInput>,
    _observe: Subscription,
    focus: FocusHandle,
    setup: Setup,
    library: Arc<Library>,
    host: String,
    name: String,
    message: String,
    busy: bool,
    fatal: bool,
    saves: Saves,
    listening: crate::profile::Listening,
    offline: bool,
    cellular: bool,
    saving: Option<SaveJob>,
    transfer: Option<crate::profile::Pin>,
    popup: Option<actions::Popup>,
    text_scale: f32,
    compact: bool,
    oldest: bool,
    show_lyrics: bool,
    lyrics: Option<String>,
    volume: u8,
    ticket: Option<u64>,
    page: Page,
    history: Vec<(Page, String, Option<String>)>,
    expanded: HashSet<String>,
    artist: Option<String>,
    artists: Vec<usize>,
    sort_menu: bool,
    by_artist: bool,
    descending: bool,
    query: String,
    rows: Vec<Row>,
    tracks: Arc<[Track]>,
    list: ListState,
    selected: Option<usize>,
    width: f32,
    columns: usize,
    palette: Palette,
    covers: HashMap<String, Option<PathBuf>>,
    pending: HashSet<String>,
    queue: queue::Queue,
    playback: Playback,
    seconds: u64,
    duration: u64,
    repeat: u8,
    seek_bounds: gpui::Bounds<gpui::Pixels>,
}

impl Reader {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let service = Service::start(
            crate::backend::configuration::Config::arguments().expect("invalid desktop arguments"),
        );
        let events = service.events.clone();
        cx.spawn_in(window, async move |this, cx| {
            while let Ok(event) = events.recv().await {
                if this
                    .update_in(cx, |this, w, cx| this.receive(event, w, cx))
                    .is_err()
                {
                    break;
                }
            }
        })
        .detach();
        let address = cx.new(SearchInput::address);
        let search = cx.new(SearchInput::new);
        search.update(cx, |field, cx| {
            field.set(Page::Home.search(), "", window, cx)
        });
        let observe = cx.observe(&search, |this, field, cx| {
            let query = field.read(cx).content.to_string();
            if query != this.query {
                this.query = query;
                this.compact = false;
                this.rebuild();
                cx.notify();
            }
        });
        let focus = cx.focus_handle().tab_stop(true);
        window.focus(&focus, cx);
        let list = ListState::new(0, ListAlignment::Top, px(80.));
        list.set_scroll_handler(cx.listener(|this, e: &gpui::ListScrollEvent, _, cx| {
            if this.compact != e.is_scrolled {
                this.compact = e.is_scrolled;
                cx.notify();
            }
        }));
        let text_scale = windows::UI::ViewManagement::UISettings::new()
            .and_then(|s| s.TextScaleFactor())
            .unwrap_or(1.) as f32;
        Self {
            service,
            address,
            search,
            _observe: observe,
            focus,
            setup: Setup::Start,
            library: Arc::default(),
            host: String::new(),
            name: String::new(),
            message: String::new(),
            busy: false,
            fatal: false,
            saves: Default::default(),
            listening: Default::default(),
            offline: false,
            cellular: false,
            saving: None,
            transfer: None,
            popup: None,
            text_scale,
            compact: false,
            oldest: false,
            show_lyrics: false,
            lyrics: None,
            volume: 100,
            ticket: None,
            page: Page::Home,
            history: vec![],
            expanded: Default::default(),
            artist: None,
            artists: vec![],
            sort_menu: false,
            by_artist: false,
            descending: false,
            query: String::new(),
            rows: vec![],
            tracks: Arc::default(),
            list,
            selected: None,
            width: 0.,
            columns: 1,
            palette: Palette::for_window(window),
            covers: Default::default(),
            pending: Default::default(),
            queue: Default::default(),
            playback: Playback::Stopped,
            seconds: 0,
            duration: 0,
            repeat: 0,
            seek_bounds: Default::default(),
        }
    }
    fn command(&mut self, c: Command) {
        if !self.busy {
            self.message.clear();
            if let Command::Save(job) = &c {
                self.saving = Some(job.clone());
                self.cellular = false;
            }
            self.busy = true;
            self.service.send(c);
        }
    }
    fn local(&self) -> bool {
        self.host.is_empty() && !self.library.id.is_empty()
    }
    fn receive(&mut self, event: Event, window: &mut Window, cx: &mut Context<Self>) {
        match event {
            Event::Library(library, address, name) => {
                let changed =
                    self.library.id != library.id || address.is_empty() != self.host.is_empty();
                let invalid = match &self.page {
                    Page::Album(id) => !library.albums.iter().any(|a| a.id == *id),
                    Page::Playlist(id) => !library.playlists.iter().any(|p| p.id == *id),
                    _ => false,
                };
                if changed {
                    self.expanded.clear();
                    self.queue = Default::default();
                    self.saves = Default::default();
                    self.listening = Default::default();
                    self.popup = None;
                    self.show_lyrics = false;
                    self.lyrics = None;
                    self.ticket = None;
                    self.playback = Playback::Stopped;
                    self.offline = false;
                    self.cellular = false;
                    self.artist = None;
                }
                if changed
                    || invalid
                    || matches!(self.setup, Setup::Confirm(..))
                    || (self.page == Page::Settings && address.is_empty())
                {
                    self.page = if address.is_empty() || matches!(self.setup, Setup::Confirm(..)) {
                        Page::Albums
                    } else {
                        Page::Home
                    };
                    self.search.update(cx, |field, cx| {
                        field.set(self.page.search(), "", window, cx)
                    });
                    window.focus(&self.focus, cx);
                    self.compact = false;
                    self.history.clear();
                    self.query.clear();
                }
                self.library = Arc::new(library);
                self.host = address;
                self.name = name;
                self.setup = Setup::Start;
                self.covers.retain(|_, v| v.is_some());
                self.rebuild();
            }
            Event::ScanProgress(ticket, label, done, total) => {
                if ticket == self.service.ticket() {
                    self.setup = Setup::Scanning(label, done, total);
                }
            }
            Event::ScanEmpty(ticket, label) => {
                if ticket == self.service.ticket() {
                    self.setup = if label.is_empty() {
                        Setup::Start
                    } else {
                        Setup::Empty(label)
                    };
                }
            }
            Event::Confirm(ticket, address, info) => {
                if ticket == self.service.ticket() {
                    if !matches!(self.setup, Setup::Address) {
                        self.address.update(cx, |field, cx| {
                            field.set("studio.example.test", &address, window, cx)
                        });
                    }
                    self.setup = Setup::Confirm(address, info);
                    window.focus(&self.focus, cx);
                }
            }
            Event::Artwork(hash, path) => {
                self.pending.remove(&hash);
                self.covers.insert(hash, path);
            }
            Event::Saves(s) => {
                let redraw = (self.page == Page::Saved && self.saves.saved != s.saved)
                    || (self.page == Page::Artists && self.saves.years != s.years);
                self.saves = s;
                if redraw {
                    self.rebuild_in_place();
                }
            }
            Event::Listening(listening) => {
                self.listening = listening;
                if matches!(self.page, Page::Favorites | Page::History) {
                    self.rebuild();
                }
            }
            Event::Saving(job, pin) => {
                self.saving = Some(job);
                self.transfer = Some(pin);
            }
            Event::Cellular(wait) => self.cellular = wait,
            Event::Online(online) => self.offline = !online,
            Event::Lyrics(ticket, text) => {
                if Some(ticket) == self.ticket {
                    self.lyrics = text;
                }
            }
            Event::Failed(ticket, reason) => {
                if Some(ticket) == self.ticket {
                    self.playback = Playback::Failed(reason);
                }
            }
            Event::Unavailable(s) => {
                self.message = s;
                self.fatal = true;
            }
            Event::Busy(ticket, b) => {
                if ticket != self.service.ticket() {
                    return;
                }
                self.busy = b;
                if !b {
                    self.saving = None;
                    self.transfer = None;
                }
            }
            Event::Message(s) => self.message = s,
            Event::Ended(key) => {
                if self.ticket == Some(key) {
                    // Starting another track would cancel the scan or host connection.
                    if self.busy
                        && matches!(
                            self.setup,
                            Setup::Scanning(..) | Setup::Address | Setup::Confirm(..)
                        )
                    {
                        self.playback = Playback::Stopped;
                        self.ticket = None;
                        self.seconds = self.duration;
                    } else if self.repeat == 2 {
                        self.play_at(self.queue.current)
                    } else if let Some(i) = (self.queue.current + 1..self.queue.tracks.len())
                        .chain(
                            0..if self.repeat == 1 {
                                self.queue.current + 1
                            } else {
                                0
                            },
                        )
                        .find(|&i| !self.offline || self.saved(&self.queue.tracks[i]))
                    {
                        self.play_at(i)
                    } else {
                        self.playback = Playback::Stopped;
                        self.ticket = None;
                        self.seconds = self.duration;
                    }
                }
            }
            Event::Playback {
                key,
                playing,
                seconds,
                duration,
            } => {
                if self.ticket != Some(key) || matches!(self.playback, Playback::Failed(_)) {
                    return;
                }
                if matches!(self.playback, Playback::Preparing) {
                    if !playing {
                        return;
                    }
                    let t = &self.queue.tracks[self.queue.current];
                    self.listening.played(&t.logical_id);
                    self.persist_listening();
                    if self.page == Page::History {
                        self.rebuild_in_place();
                    }
                }
                let next = (playing, seconds as u64, duration as u64);
                if (
                    matches!(self.playback, Playback::Playing),
                    self.seconds,
                    self.duration,
                ) == next
                {
                    return;
                }
                self.playback = if playing {
                    Playback::Playing
                } else {
                    Playback::Paused
                };
                self.seconds = next.1;
                self.duration = next.2;
            }
        }
        cx.notify();
    }

    fn persist_listening(&self) {
        self.service.send(Command::Listening(
            self.library.id.clone(),
            self.listening.clone(),
        ));
    }
    fn rebuild_in_place(&mut self) {
        let prev = self.list.logical_scroll_top();
        self.rebuild();
        if prev.item_ix < self.rows.len() {
            self.list.scroll_to(prev);
        }
    }
    fn album_for(&self, t: &Track) -> Option<String> {
        self.library
            .albums
            .iter()
            .find(|a| {
                a.tracks
                    .iter()
                    .any(|v| v.logical_id == t.logical_id && v.hash == t.hash)
            })
            .map(|a| a.id.clone())
    }
    fn show_artist(
        &mut self,
        name: String,
        origin: Option<String>,
        w: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.history
            .push((self.page.clone(), self.query.clone(), self.artist.clone()));
        self.artist = Some(name);
        self.open(Page::Artists, String::new(), w, cx);
        if let Some(id) = origin {
            self.center_album(&id, w);
        }
    }
    fn navigate(&mut self, page: Page, window: &mut Window, cx: &mut Context<Self>) {
        if matches!(page, Page::Album(_) | Page::Now | Page::Settings)
            || (self.page == Page::Home && page == Page::Recent)
        {
            if self.page == page {
                return;
            }
            self.history
                .push((self.page.clone(), self.query.clone(), self.artist.clone()));
        } else {
            self.history.clear();
            self.artist = None;
        }
        self.open(page, String::new(), window, cx);
    }
    fn back(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let (page, query, artist) = self.history.pop().unwrap_or_default();
        self.artist = artist;
        let previous = self.page.clone();
        self.open(page, query, window, cx);
        if let Page::Album(id) = previous {
            self.center_album(&id, window);
        }
    }
    fn center_album(&mut self, id: &str, window: &Window) {
        if let Some(item_ix) = self.rows.iter().position(|r| match r {
            Row::Grid(g) => g.iter().any(|&i| self.library.albums[i].id == id),
            Row::ArtistAlbum(i) => self.library.albums[*i].id == id,
            _ => false,
        }) {
            let height = window.viewport_size().height.to_f64() as f32
                - 52.
                - if self.page == Page::Artists { 104. } else { 0. }
                - if self.queue.tracks.is_empty() {
                    0.
                } else {
                    92.
                };
            let item_height = match self.rows[item_ix] {
                Row::ArtistAlbum(i) => {
                    (self.library.albums[i].tracks.len() as f32 * 48. + 84.).max(240.)
                }
                _ => self.card_size() + 92.,
            };
            if item_ix == 0 {
                self.list.scroll_to(ListOffset::default());
                return;
            }
            let inset = (height - item_height).max(0.) / 2.;
            self.list.scroll_to(ListOffset {
                item_ix,
                offset_in_item: px(-inset),
            });
        }
    }
    fn open(&mut self, page: Page, query: String, window: &mut Window, cx: &mut Context<Self>) {
        self.page = page;
        self.compact = false;
        self.popup = None;
        self.show_lyrics = false;
        self.query = query;
        self.sort_menu = false;
        self.setup = Setup::Start;
        self.message.clear();
        self.search.update(cx, |field, cx| {
            field.set(self.page.search(), &self.query, window, cx)
        });
        if self.page == Page::Settings {
            self.address.update(cx, |field, cx| {
                field.set("studio.example.test", &self.host, window, cx)
            });
        }
        window.focus(&self.focus, cx);
        self.rebuild();
        cx.notify();
    }
    fn card_size(&self) -> f32 {
        ((self.width - 64. + 20.) / self.columns as f32 - 20.).floor()
    }
    fn year(&self, album: &crate::backend::Album) -> Option<u16> {
        album.year.or_else(|| {
            album
                .tracks
                .iter()
                .find_map(|t| self.saves.years.get(t.hash.as_ref()?).copied())
        })
    }
    fn rebuild(&mut self) {
        let lib = &self.library;
        self.selected = None;
        self.rows.clear();
        let q = self.query.to_lowercase();
        let matches = |s: &str| q.is_empty() || s.to_lowercase().contains(&q);
        self.tracks = Arc::default();
        match &self.page {
            Page::Home | Page::Saved | Page::Albums | Page::Hidden | Page::Recent => {
                let mut albums: Vec<_> = lib
                    .albums
                    .iter()
                    .enumerate()
                    .filter(|(_, a)| {
                        a.hidden == (self.page == Page::Hidden)
                            && (self.page != Page::Saved || a.tracks.iter().any(|t| self.saved(t)))
                            && (matches(&a.title) || matches(&a.artist))
                    })
                    .collect();
                if matches!(self.page, Page::Home | Page::Recent) {
                    albums.sort_by_key(|(_, a)| std::cmp::Reverse(a.added));
                    if self.page == Page::Home {
                        if q.is_empty() {
                            if !albums.is_empty() {
                                self.rows.push(Row::RecentHeader);
                            }
                            albums.truncate(self.columns * 3);
                        } else {
                            for (i, _) in lib
                                .artists
                                .iter()
                                .enumerate()
                                .filter(|(_, a)| matches(a))
                                .take(4)
                            {
                                self.rows.push(Row::ArtistLink(i));
                            }
                            if !albums.is_empty() {
                                self.rows
                                    .push(Row::Caption(crate::i18n::strings().albums.into()));
                            }
                            self.tracks = lib.tracks.clone();
                        }
                    }
                } else {
                    if self.by_artist {
                        albums.sort_by(|(_, a), (_, b)| {
                            natord::compare_ignore_case(&a.artist, &b.artist)
                        })
                    }
                    if self.descending {
                        albums.reverse()
                    }
                }
                let mut previous = None;
                for (i, a) in albums {
                    if self.page == Page::Recent {
                        let label = a
                            .added
                            .and_then(chrono::DateTime::from_timestamp_millis)
                            .map(|d| {
                                use chrono::Datelike as _;
                                let local = d.with_timezone(&chrono::Local);
                                (crate::i18n::strings().month_year)(local.year(), local.month())
                            })
                            .unwrap_or_else(|| crate::i18n::strings().date_added_unknown.into());
                        if previous.as_ref() != Some(&label) {
                            self.rows.push(Row::Caption(label.clone()));
                            previous = Some(label);
                        }
                    }
                    if let Some(Row::Grid(g)) = self.rows.last_mut()
                        && g.len() < self.columns
                    {
                        g.push(i)
                    } else {
                        self.rows.push(Row::Grid(vec![i]))
                    }
                }
            }
            Page::Artists => {
                self.artists = lib
                    .artists
                    .iter()
                    .enumerate()
                    .filter(|(_, a)| matches(a))
                    .map(|(i, _)| i)
                    .collect();
                if let Some(name) = &self.artist
                    && matches(name)
                {
                    let mut indices = Vec::new();
                    for (i, a) in lib.albums.iter().enumerate() {
                        if !a.hidden
                            && ((a.detail_artist != "V.A." && &a.detail_artist == name)
                                || a.tracks.iter().any(|t| &t.artist == name))
                        {
                            indices.push(i);
                        }
                    }
                    indices.sort_by_key(|&i| {
                        let year = self.year(&lib.albums[i]);
                        (
                            year.is_none(),
                            year.map(|y| if self.oldest { y } else { u16::MAX - y }),
                        )
                    });
                    self.tracks = indices
                        .iter()
                        .flat_map(|&i| {
                            let a = &lib.albums[i];
                            a.tracks
                                .iter()
                                .filter(move |t| &a.detail_artist == name || &t.artist == name)
                                .cloned()
                        })
                        .collect();
                    self.rows.extend(indices.into_iter().map(Row::ArtistAlbum));
                }
            }
            Page::Favorites => {
                self.tracks = lib
                    .tracks
                    .iter()
                    .filter(|t| self.listening.favorites.contains(&t.logical_id))
                    .cloned()
                    .collect()
            }
            Page::History => {
                let tracks: HashMap<_, _> = lib.tracks.iter().map(|t| (&t.logical_id, t)).collect();
                self.tracks = self
                    .listening
                    .recent
                    .iter()
                    .filter_map(|id| tracks.get(id).copied().cloned())
                    .collect();
            }
            Page::Songs => self.tracks = lib.tracks.clone(),
            Page::Album(id) => {
                if let Some(a) = lib.albums.iter().find(|a| a.id == *id) {
                    self.tracks = a.tracks.clone();
                    self.rows.push(Row::Detail);
                }
            }
            Page::Playlist(id) => {
                if let Some(p) = lib.playlists.iter().find(|p| p.id == *id) {
                    self.tracks = p.tracks.clone();
                    self.rows.push(Row::Detail);
                }
            }
            Page::Now => {
                self.tracks = self.queue.tracks.clone();
                self.rows.push(Row::Detail);
                if self.show_lyrics {
                    self.rows.push(Row::Lyrics);
                }
            }
            Page::Settings => {}
        }
        if self.page != Page::Artists && !self.show_lyrics {
            let mut first = true;
            for (i, t) in self.tracks.iter().enumerate() {
                if q.is_empty()
                    || t.search_title.contains(&q)
                    || matches(&t.artist)
                    || matches(&t.album)
                {
                    if first && self.page == Page::Home {
                        self.rows
                            .push(Row::Caption(crate::i18n::strings().songs.into()));
                        first = false;
                    }
                    self.rows.push(Row::Track(i));
                }
            }
        }
        if !self.rows.is_empty() {
            self.rows.push(Row::Footer)
        }
        self.list.reset(self.rows.len());
    }
}
