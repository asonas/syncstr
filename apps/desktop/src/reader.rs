mod browse;
mod player;
mod shell;
use crate::{
    backend::{Action, Command, Event, Library, Service},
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
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
};

#[derive(Clone, PartialEq, Default)]
enum Page {
    Recent,
    #[default]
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
        match self {
            Self::Artists => "アーティストを検索",
            Self::Recent | Self::Albums | Self::Hidden => "アルバムを検索",
            Self::Now => "キューを検索",
            _ => "曲を検索",
        }
    }
}

enum Row {
    Caption(String),
    Grid(Vec<usize>),
    ArtistAlbum(usize),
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

pub struct Reader {
    service: Service,
    address: Entity<SearchInput>,
    search: Entity<SearchInput>,
    _observe: Subscription,
    focus: FocusHandle,
    confirm: Option<(String, crate::backend::Info)>,
    library: Arc<Library>,
    host: String,
    name: String,
    message: String,
    busy: bool,
    fatal: bool,
    saves: Saves,
    page: Page,
    history: Vec<(Page, String)>,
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
    queue: Arc<[Track]>,
    current: usize,
    playing: bool,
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
        cx.spawn(async move |this, cx| {
            while let Ok(event) = events.recv().await {
                if this.update(cx, |this, cx| this.receive(event, cx)).is_err() {
                    break;
                }
            }
        })
        .detach();
        let address = cx.new(SearchInput::address);
        let search = cx.new(SearchInput::new);
        search.update(cx, |field, cx| {
            field.set(Page::Albums.search(), "", window, cx)
        });
        let observe = cx.observe(&search, |this, field, cx| {
            let query = field.read(cx).content.to_string();
            if query != this.query {
                this.query = query;
                this.rebuild();
                cx.notify();
            }
        });
        window.focus(&address.read(cx).focus.clone(), cx);
        Self {
            service,
            address,
            search,
            _observe: observe,
            focus: cx.focus_handle().tab_stop(true),
            confirm: None,
            library: Arc::default(),
            host: String::new(),
            name: String::new(),
            message: String::new(),
            busy: false,
            fatal: false,
            saves: Default::default(),
            page: Page::Albums,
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
            list: ListState::new(0, ListAlignment::Top, px(80.)),
            selected: None,
            width: 0.,
            columns: 1,
            palette: Palette::for_window(window),
            covers: Default::default(),
            pending: Default::default(),
            queue: Arc::default(),
            current: 0,
            playing: false,
            seconds: 0,
            duration: 0,
            repeat: 0,
            seek_bounds: Default::default(),
        }
    }
    fn command(&mut self, c: Command) {
        if !self.busy {
            self.message.clear();
            self.busy = true;
            self.service.send(c);
        }
    }
    fn receive(&mut self, event: Event, cx: &mut Context<Self>) {
        match event {
            Event::Library(library, address, name) => {
                let changed = self.library.id != library.id;
                let invalid = match &self.page {
                    Page::Album(id) => !library.albums.iter().any(|a| a.id == *id),
                    Page::Playlist(id) => !library.playlists.iter().any(|p| p.id == *id),
                    _ => false,
                };
                if changed {
                    self.expanded.clear();
                    self.queue = Arc::default();
                    self.artist = None;
                }
                if changed || invalid || self.page == Page::Settings {
                    self.page = Page::Albums;
                    self.history.clear();
                    self.query.clear();
                }
                self.library = Arc::new(library);
                self.host = address;
                self.name = name;
                self.confirm = None;
                self.covers.retain(|_, v| v.is_some());
                self.rebuild();
            }
            Event::Confirm(address, info) => {
                self.confirm = Some((address, info));
                self.page = Page::Settings;
            }
            Event::Artwork(hash, path) => {
                self.pending.remove(&hash);
                self.covers.insert(hash, path);
            }
            Event::Saves(s) => self.saves = s,
            Event::Unavailable(s) => {
                self.message = s;
                self.fatal = true;
            }
            Event::Busy(b) => self.busy = b,
            Event::Message(s) => self.message = s,
            Event::Ended(key) => {
                if self.queue.get(self.current).is_some_and(|t| t.id == key) {
                    if self.repeat == 2 {
                        self.play_at(self.current)
                    } else if self.current + 1 < self.queue.len() || self.repeat == 1 {
                        self.advance(true)
                    } else {
                        self.playing = false;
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
                if self.queue.get(self.current).is_none_or(|t| t.id != key) {
                    return;
                }
                let next = (playing, seconds as u64, duration as u64);
                if (self.playing, self.seconds, self.duration) == next {
                    return;
                }
                (self.playing, self.seconds, self.duration) = next;
            }
        }
        cx.notify();
    }

    fn navigate(&mut self, page: Page, window: &mut Window, cx: &mut Context<Self>) {
        if matches!(page, Page::Album(_) | Page::Now | Page::Settings) {
            if self.page == page {
                return;
            }
            self.history.push((self.page.clone(), self.query.clone()));
        } else {
            self.history.clear();
            self.artist = None;
        }
        self.open(page, String::new(), window, cx);
    }
    fn back(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let (page, query) = self.history.pop().unwrap_or_default();
        let previous = self.page.clone();
        self.open(page, query, window, cx);
        if let Page::Album(id) = previous
            && let Some(item_ix) = self.rows.iter().position(
                |r| matches!(r,Row::Grid(g) if g.iter().any(|&i|self.library.albums[i].id==id)),
            )
        {
            let height = window.viewport_size().height.to_f64() as f32 - 52.;
            let inset = (height - self.card_size() - 92.).max(0.) / 2.;
            self.list.scroll_to(ListOffset {
                item_ix,
                offset_in_item: px(-inset),
            });
        }
    }
    fn open(&mut self, page: Page, query: String, window: &mut Window, cx: &mut Context<Self>) {
        self.page = page;
        self.query = query;
        self.sort_menu = false;
        self.confirm = None;
        self.message.clear();
        self.search.update(cx, |field, cx| {
            field.set(self.page.search(), &self.query, window, cx)
        });
        if self.page == Page::Settings {
            self.address.update(cx, |field, cx| {
                field.set("https://music.example.ts.net", &self.host, window, cx)
            });
            window.focus(&self.address.read(cx).focus.clone(), cx);
        } else {
            window.focus(&self.focus, cx);
        }
        self.rebuild();
        cx.notify();
    }
    fn card_size(&self) -> f32 {
        ((self.width - 64. + 20.) / self.columns as f32 - 20.).floor()
    }
    fn rebuild(&mut self) {
        let lib = &self.library;
        self.selected = None;
        self.rows.clear();
        let q = self.query.to_lowercase();
        let matches = |s: &str| q.is_empty() || s.to_lowercase().contains(&q);
        self.tracks = Arc::default();
        match &self.page {
            Page::Albums | Page::Hidden | Page::Recent => {
                let mut albums: Vec<_> = lib
                    .albums
                    .iter()
                    .enumerate()
                    .filter(|(_, a)| {
                        a.hidden == (self.page == Page::Hidden)
                            && (matches(&a.title) || matches(&a.artist))
                    })
                    .collect();
                if self.page == Page::Recent {
                    albums.sort_by_key(|(_, a)| std::cmp::Reverse(a.added));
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
                                d.with_timezone(&chrono::Local)
                                    .format("%Y年%-m月")
                                    .to_string()
                            })
                            .unwrap_or_else(|| "追加日不明".into());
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
                    self.rows.push(Row::Caption(name.clone()));
                    for (i, a) in lib.albums.iter().enumerate() {
                        if !a.hidden
                            && ((a.detail_artist != "V.A." && &a.detail_artist == name)
                                || a.tracks.iter().any(|t| &t.artist == name))
                        {
                            self.rows.push(Row::ArtistAlbum(i));
                        }
                    }
                }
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
                self.tracks = self.queue.clone();
                self.rows.push(Row::Detail);
            }
            Page::Settings => {}
        }
        for (i, t) in self.tracks.iter().enumerate() {
            if q.is_empty()
                || t.search_title.contains(&q)
                || matches(&t.artist)
                || matches(&t.album)
            {
                self.rows.push(Row::Track(i));
            }
        }
        if !self.rows.is_empty() {
            self.rows.push(Row::Footer)
        }
        self.list.reset(self.rows.len());
    }
}
