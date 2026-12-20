use super::*;

impl Reader {
    pub(super) fn art(&mut self, hash: Option<&str>, size: f32) -> AnyElement {
        let c = self.palette;
        let mut frame = div()
            .size(px(size))
            .flex_none()
            .relative()
            .overflow_hidden()
            .rounded_md()
            .bg(rgb(c.control))
            .text_color(rgb(c.secondary))
            .flex()
            .items_center()
            .justify_center();
        if let Some(hash) = hash {
            if let Some(Some(path)) = self.covers.get(hash) {
                frame = frame.child(
                    gpui::img(path.clone())
                        .size_full()
                        .object_fit(gpui::ObjectFit::Cover),
                );
            } else if !self.covers.contains_key(hash)
                && self.pending.len() < 3
                && self.pending.insert(hash.to_owned())
            {
                self.service.send(Command::Artwork(hash.to_owned()));
            }
        }
        if !hash.is_some_and(|h| self.covers.get(h).is_some_and(Option::is_some)) {
            frame = frame.child(icon("music", size * 0.32, c.secondary));
        }
        frame
            .child(
                div()
                    .absolute()
                    .inset_0()
                    .rounded_md()
                    .border_1()
                    .border_color(gpui::rgba(0x82848d4d)),
            )
            .into_any_element()
    }
    fn artist_width(&self) -> f32 {
        if self.width < 800. { 180. } else { 300. }
    }
    pub(super) fn artist_browser(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        div()
            .w(px(self.artist_width()))
            .flex_none()
            .border_r_1()
            .border_color(rgb(c.border))
            .px_2()
            .when(!self.queue.tracks.is_empty(), |s| s.pb(px(100.)))
            .child(
                uniform_list(
                    "artists",
                    self.artists.len(),
                    cx.processor(move |this, range: std::ops::Range<usize>, _, cx| {
                        range
                            .map(|i| {
                                let id = this.artists[i];
                                let name = this.library.artists[id].clone();
                                let selected = this.artist.as_ref() == Some(&name);
                                button(("artist", id), name.clone())
                                    .h(px(48.))
                                    .w_full()
                                    .px_2()
                                    .gap_2()
                                    .justify_start()
                                    .when(selected, |s| s.bg(rgb(BLUE)).text_color(rgb(0xffffff)))
                                    .when(!selected, |s| s.hover(|s| s.bg(rgb(c.control))))
                                    .child(
                                        div()
                                            .size(px(32.))
                                            .flex_none()
                                            .rounded_full()
                                            .flex()
                                            .items_center()
                                            .justify_center()
                                            .bg(rgb(c.control))
                                            .text_color(rgb(c.text))
                                            .child(icon("users", 20., c.text)),
                                    )
                                    .child(div().truncate().child(name.clone()))
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.artist = Some(name.clone());
                                        this.rebuild();
                                        cx.notify()
                                    }))
                            })
                            .collect()
                    }),
                )
                .h_full(),
            )
            .into_any_element()
    }
    pub(super) fn artist_header(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();

        let oldest = self.oldest;
        let mut group = div()
            .flex_none()
            .px_4()
            .pb_5()
            .flex()
            .flex_col()
            .gap_4()
            .child(
                div()
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_size(px(24.))
                    .line_height(px(32.))
                    .child(self.artist.clone().unwrap_or_default()),
            );
        let mut actions = div().flex().flex_wrap().gap_2();
        for (shuffle, label) in [(false, tr.play_all), (true, tr.shuffle)] {
            actions = actions.child(
                button(label, label)
                    .px_4()
                    .h(px(36.))
                    .when(shuffle, |s| s.bg(rgb(c.control)).text_color(rgb(c.accent)))
                    .when(!shuffle, |s| s.bg(rgb(BLUE)).text_color(rgb(0xffffff)))
                    .child(label)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.start(this.tracks.clone(), 0, shuffle);
                        cx.notify()
                    })),
            );
        }
        group = group.child(
            actions.child(
                button("year", tr.sort_year_order)
                    .h(px(36.))
                    .px_2()
                    .gap_2()
                    .text_color(rgb(c.accent))
                    .child(icon("album-sort", 16., c.accent))
                    .child(if oldest {
                        tr.oldest_first
                    } else {
                        tr.newest_first
                    })
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.oldest = !this.oldest;
                        this.rebuild();
                        cx.notify()
                    })),
            ),
        );
        group.into_any_element()
    }
    pub(super) fn row(&mut self, i: usize, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let lib = self.library.clone();
        let Some(row) = self.rows.get(i) else {
            return div().into_any_element();
        };
        match row {
            Row::RecentHeader => div()
                .w_full()
                .gap_4()
                .px_8()
                .pt_5()
                .pb_4()
                .flex()
                .flex_wrap()
                .items_center()
                .justify_between()
                .child(
                    div()
                        .text_size(px(24.))
                        .line_height(px(32.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(tr.recently_added),
                )
                .child(
                    button("see-all", tr.see_all_recent)
                        .h(px(32.))
                        .gap_1()
                        .text_color(rgb(c.accent))
                        .child(tr.see_all)
                        .child(icon("chevron-right", 16., c.accent))
                        .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::Recent, w, cx))),
                )
                .into_any_element(),
            Row::ArtistLink(ix) => {
                let name = lib.artists[*ix].clone();
                button(("artist-link", *ix), name.clone())
                    .w_full()
                    .justify_start()
                    .gap_2()
                    .px_8()
                    .h(px(44.))
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(icon("users", 20., c.accent))
                    .child(name.clone())
                    .on_click(cx.listener(move |this, _, w, cx| {
                        this.show_artist(name.clone(), None, w, cx)
                    }))
                    .into_any_element()
            }
            Row::Lyrics => {
                let t = self.queue.tracks.get(self.queue.current);
                let text = self
                    .lyrics
                    .clone()
                    .or_else(|| t.and_then(|t| lib.lyrics.get(&t.logical_id).cloned()))
                    .unwrap_or_else(|| tr.no_lyrics.into());
                div()
                    .px_8()
                    .py_4()
                    .text_size(px(18.))
                    .line_height(px(30.))
                    .child(text)
                    .into_any_element()
            }
            Row::Caption(s) => div()
                .w_full()
                .px_8()
                .pt_5()
                .pb_4()
                .text_size(px(24.))
                .line_height(px(32.))
                .font_weight(FontWeight::SEMIBOLD)
                .truncate()
                .child(s.clone())
                .into_any_element(),
            Row::Grid(ids) => {
                let size = self.card_size();
                let mut grid = div()
                    .flex()
                    .gap_5()
                    .px_8()
                    .pb_8()
                    .when(i == 0, |s| s.pt(px(if self.local() { 8. } else { 32. })));
                for id in ids.clone() {
                    let album = &lib.albums[id];
                    let key = album.id.clone();
                    grid = grid.child(
                        button(("album", id), format!("{} — {}", album.title, album.artist))
                            .w(px(size))
                            .flex_col()
                            .items_start()
                            .hover(|s| s.text_color(rgb(c.accent)))
                            .child(self.art(album.tracks[0].cover.as_deref(), size))
                            .child(
                                div()
                                    .w_full()
                                    .mt_2()
                                    .font_weight(FontWeight::MEDIUM)
                                    .child(album.title.clone()),
                            )
                            .child(
                                div()
                                    .w_full()
                                    .mt_1()
                                    .text_size(px(12. * self.text_scale))
                                    .text_color(rgb(c.secondary))
                                    .child(album.artist.clone()),
                            )
                            .when(self.page == Page::Saved, |s| {
                                let count = album.tracks.iter().filter(|t| self.saved(t)).count();
                                let total = album.tracks.len();
                                s.child(div().text_xs().text_color(rgb(c.accent)).child(
                                    if count == total {
                                        (tr.grid_saved_all)(total)
                                    } else {
                                        (tr.grid_saved_partial)(count, total)
                                    },
                                ))
                            })
                            .on_click(cx.listener(move |this, _, w, cx| {
                                this.navigate(Page::Album(key.clone()), w, cx)
                            })),
                    );
                }
                grid.into_any_element()
            }
            Row::ArtistAlbum(index) => {
                let index = *index;
                let album = &lib.albums[index];
                let key = album.id.clone();
                let wide = self.width - self.artist_width() >= 580.;
                let size = if wide {
                    ((self.width - self.artist_width() - 96.) * 0.35).min(356.)
                } else {
                    (self.width - self.artist_width() - 64.).min(180.)
                };
                let tracks = album.tracks.clone();
                let start = tracks.clone();
                let mut group = div()
                    .when(wide, |s| s.flex_1())
                    .when(!wide, |s| s.w_full())
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .items_center()
                            .mb_4()
                            .when(!wide, |s| s.flex_col().items_start())
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .max_w_full()
                                    .flex()
                                    .flex_col()
                                    .child(
                                        div()
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_lg()
                                            .child(album.title.clone()),
                                    )
                                    .child(
                                        div().text_xs().text_color(rgb(c.secondary)).child(
                                            self.year(album)
                                                .map(tr.year_label)
                                                .unwrap_or_else(|| tr.year_unknown.into()),
                                        ),
                                    ),
                            )
                            .child(
                                button(("artist-play", index), tr.play)
                                    .h(px(36.))
                                    .w(px(112.))
                                    .bg(rgb(BLUE))
                                    .text_color(rgb(0xffffff))
                                    .gap_2()
                                    .child(icon("filled-play", 16., 0xffffff))
                                    .child(tr.play)
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.start(start.clone(), 0, false);
                                        cx.notify()
                                    })),
                            ),
                    );
                for j in 0..tracks.len() {
                    group = group.child(self.track_row(tracks.clone(), j, None, cx));
                }
                div()
                    .id(("artist-group", index))
                    .w_full()
                    .flex()
                    .when(wide, |s| s.px_8())
                    .when(!wide, |s| s.px_4())
                    .pb_8()
                    .gap_5()
                    .when(!wide, |s| s.flex_col().items_center())
                    .child(
                        button(("open-album", index), album.title.clone())
                            .child(self.art(album.tracks[0].cover.as_deref(), size))
                            .on_click(cx.listener(move |this, _, w, cx| {
                                this.navigate(Page::Album(key.clone()), w, cx)
                            })),
                    )
                    .child(group)
                    .into_any_element()
            }
            Row::Detail => self.detail(cx),
            Row::Track(ix) => self.track_row(self.tracks.clone(), *ix, Some(i), cx),
            Row::Footer => {
                let count = self
                    .rows
                    .iter()
                    .filter(|r| matches!(r, Row::Track(_)))
                    .count();
                let duration = self.tracks.iter().filter_map(|t| t.seconds).sum::<u64>();
                div()
                    .px_8()
                    .pt_5()
                    .pb(px(112.))
                    .text_color(rgb(c.secondary))
                    .text_size(px(12.))
                    .when(
                        !self.tracks.is_empty()
                            && !(self.local()
                                && matches!(self.page, Page::Album(_))
                                && self.query.is_empty())
                            && !self.show_lyrics
                            && !matches!(self.page, Page::Artists | Page::Home),
                        |s| {
                            s.child(if count == 0 {
                                tr.no_results.to_string()
                            } else if self.query.is_empty() && duration > 0 {
                                (tr.tracks_and_minutes)(count, duration.div_ceil(60))
                            } else {
                                (tr.tracks_count)(count)
                            })
                        },
                    )
                    .into_any_element()
            }
        }
    }
    fn detail(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let lib = self.library.clone();
        let tracks = self.tracks.clone();
        let wide = self.width >= 640.;
        let size = if wide { 272. } else { 192. };
        let now = self.page == Page::Now;
        let (title, artist, art) = match self.page.clone() {
            Page::Album(id) => {
                let Some(a) = lib.albums.iter().find(|a| a.id == id) else {
                    return div().into_any_element();
                };
                (
                    a.title.clone(),
                    a.detail_artist.clone(),
                    self.art(a.tracks[0].cover.as_deref(), size),
                )
            }
            Page::Playlist(id) => {
                let Some(p) = lib.playlists.iter().find(|p| p.id == id) else {
                    return div().into_any_element();
                };
                let mut covers = vec![];
                for h in tracks.iter().filter_map(|t| t.cover.as_deref()) {
                    if !covers.contains(&h) {
                        covers.push(h)
                    }
                    if covers.len() == 4 {
                        break;
                    }
                }
                let cover = if covers.len() < 4 {
                    self.art(covers.first().copied(), size)
                } else {
                    let mut tiles = div()
                        .size(px(size))
                        .flex_none()
                        .flex()
                        .flex_wrap()
                        .rounded_md()
                        .overflow_hidden();
                    for h in covers {
                        tiles = tiles.child(self.art(Some(h), size / 2.))
                    }
                    tiles.into_any_element()
                };
                (
                    p.name.clone(),
                    if p.conflicted {
                        tr.playlist_conflicted.into()
                    } else {
                        String::new()
                    },
                    cover,
                )
            }
            Page::Now => {
                let Some(t) = tracks.get(self.queue.current) else {
                    return div().into_any_element();
                };
                (
                    t.title.clone(),
                    t.artist.clone(),
                    self.art(t.cover.as_deref(), size),
                )
            }
            _ => return div().into_any_element(),
        };
        let origin = match &self.page {
            Page::Album(id) => Some(id.clone()),
            Page::Now => self.album_for(&tracks[self.queue.current]),
            _ => None,
        };
        let year = origin
            .as_ref()
            .and_then(|id| lib.albums.iter().find(|a| a.id == *id))
            .and_then(|a| self.year(a));
        let mut metadata = div()
            .min_w_0()
            .flex()
            .flex_col()
            .gap_2()
            .when(wide, |s| {
                s.flex_1()
                    .min_h(px(size))
                    .pt(px(if now { 0. } else { 48. }))
            })
            .when(!wide, |s| s.items_center().w_full());
        let heading = div()
            .w_full()
            .when(!wide, |s| s.text_center())
            .text_size(px((if wide { 28. } else { 22. }) * self.text_scale))
            .line_height(px(36. * self.text_scale))
            .font_weight(FontWeight::BOLD)
            .child(title.clone());
        if now && let Some(id) = origin.clone() {
            metadata = metadata.child(
                button("now-album", (tr.open_album_of)(&title))
                    .w_full()
                    .hover(|s| s.text_color(rgb(c.accent)))
                    .child(heading)
                    .on_click(cx.listener(move |this, _, w, cx| {
                        this.navigate(Page::Album(id.clone()), w, cx)
                    })),
            );
        } else {
            metadata = metadata.child(heading);
        }
        if !artist.is_empty() {
            let name = div()
                .max_w_full()
                .when(!wide, |s| s.text_center())
                .font_weight(FontWeight::SEMIBOLD)
                .text_size(px(20. * self.text_scale))
                .line_height(px(26. * self.text_scale))
                .child(artist.clone());
            if origin.is_some() && artist != "V.A." && lib.artists.contains(&artist) {
                metadata = metadata.child(
                    button("show-artist", artist.clone())
                        .max_w_full()
                        .when(wide, |s| s.justify_start())
                        .text_color(rgb(if self.local() && !now {
                            c.secondary
                        } else {
                            c.accent
                        }))
                        .child(name)
                        .on_click(cx.listener(move |this, _, w, cx| {
                            this.show_artist(artist.clone(), origin.clone(), w, cx)
                        })),
                );
            } else {
                metadata = metadata.child(name.text_color(rgb(c.secondary)));
            }
        }
        if now {
            metadata = metadata.child(self.full_controls(cx));
        } else {
            let mut info = (tr.tracks_count)(tracks.len());
            if self.local()
                && let Some(year) = year
            {
                info = format!("{}  ·  {info}", (tr.year_label)(year));
            }
            if let Some(total) = tracks.iter().map(|t| t.seconds).sum::<Option<u64>>()
                && total > 0
            {
                if self.local() && total >= 60 {
                    info.push_str(&format!("  ·  {}", (tr.minutes)(total / 60)));
                } else {
                    info.push_str(&format!(
                        "  ·  {}",
                        (tr.minutes_seconds)(total / 60, total % 60)
                    ));
                }
            }
            metadata = metadata
                .child(
                    div()
                        .text_color(rgb(c.secondary))
                        .text_size(px(12.))
                        .child(info),
                )
                .when(wide, |s| s.child(div().flex_1()));
            if tracks.iter().any(|t| t.available) {
                metadata = metadata.child(self.album_controls(tracks, cx));
            }
        }
        div()
            .w_full()
            .flex()
            .px_8()
            .pb(px(if self.local() && !now { 32. } else { 20. }))
            .when(wide, |s| s.gap_8())
            .when(!wide, |s| s.flex_col().items_center().gap_4())
            .child(art)
            .child(metadata)
            .into_any_element()
    }
    pub(super) fn headings(&self) -> AnyElement {
        let tr = crate::i18n::strings();
        div()
            .h(px(32.))
            .px_8()
            .gap_2()
            .flex_none()
            .flex()
            .items_center()
            .text_color(rgb(self.palette.secondary))
            .text_size(px(12.))
            .child(div().flex_1().child(tr.column_title))
            .child(div().w(relative(0.24)).child(tr.column_artist))
            .when(self.width >= 640., |s| {
                s.child(div().w(relative(0.27)).child(tr.column_album))
            })
            .child(div().w(px(56.)).text_right().child(tr.column_time))
            .child(div().w(px(60.)))
            .into_any_element()
    }
    fn track_row(
        &self,
        tracks: Arc<[Track]>,
        index: usize,
        row: Option<usize>,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let t = &tracks[index];
        let c = self.palette;
        let tr = crate::i18n::strings();
        let songs = self.page == Page::Songs;
        let artist = self.page == Page::Artists;
        let current = self.is_current(t, index);
        let selected = row.is_some() && row == self.selected;
        let active = current;
        let stacked = !songs && (artist || self.width < 640. || self.text_scale >= 1.5);
        let compact_artist = artist && self.width - self.artist_width() < 400.;
        let saved = self.saved(t);
        let pending = self.pending(t);
        let transferring = self.transfer.as_ref() == Some(&t.pin());
        let failed = pending && self.saves.failures.contains_key(&t.logical_id);
        let needs_host = self.offline && !saved;
        let status = if !t.available {
            tr.track_unavailable
        } else if saved {
            tr.track_saved
        } else if transferring {
            tr.track_saving
        } else if pending && self.cellular {
            tr.track_waiting_wifi
        } else if failed {
            tr.track_save_failed
        } else if pending {
            tr.track_save_pending
        } else if needs_host {
            tr.needs_connection
        } else {
            ""
        };
        let mut line = div()
            .id(("track", index))
            .group("track")
            .role(Role::ListBoxOption)
            .aria_selected(selected || (current && self.selected.is_none()))
            .when_some(row, |s, i| s.aria_position_in_set(i))
            .when(selected, |s| s.aria_active_descendant())
            .aria_label(format!(
                "{} — {} · {} {} {}",
                t.title,
                t.artist,
                t.album,
                status,
                if current { self.playback.label() } else { "" }
            ))
            .accessibility_id(format!("track-{}-{index}", t.id))
            .flex()
            .w_full()
            .gap_2()
            .items_center()
            .min_h(px((if songs { 32. } else { 48. }) * self.text_scale))
            .overflow_hidden()
            .when(songs, |s| {
                s.px_8()
                    .when(row.unwrap_or(index) % 2 == 1, |r| r.bg(rgb(c.sidebar)))
            })
            .when(!songs, |s| {
                s.px_2()
                    .when(compact_artist, |s| s.gap_1())
                    .rounded_md()
                    .border_b_1()
                    .border_color(rgb(c.border))
            })
            .when(active, |s| s.bg(rgb(BLUE)).text_color(rgb(0xffffff)))
            .when(selected && !active, |s| s.bg(rgb(c.control)))
            .when(!active, |s| s.hover(|s| s.bg(rgb(c.control))))
            .when(t.available, |s| s.cursor_pointer())
            .when((!t.available || needs_host) && !active, |s| {
                s.text_color(rgb(c.secondary))
            });
        if !songs {
            let number = if matches!(self.page, Page::Album(_) | Page::Artists) {
                t.number.unwrap_or(index as i64 + 1)
            } else {
                index as i64 + 1
            };
            line = line.child(
                div()
                    .relative()
                    .flex()
                    .items_center()
                    .justify_center()
                    .w(px(24.))
                    .flex_none()
                    .text_size(px(12.))
                    .when(!current, |s| {
                        s.child(
                            div()
                                .group_hover("track", |s| s.opacity(0.))
                                .child(number.to_string()),
                        )
                    })
                    .child(
                        div()
                            .absolute()
                            .when(!current, |s| {
                                s.opacity(0.).group_hover("track", |s| s.opacity(1.))
                            })
                            .child(icon(
                                if current {
                                    match self.playback {
                                        Playback::Playing if self.local() => "filled-play",
                                        Playback::Playing => "activity",
                                        Playback::Preparing => "refresh",
                                        Playback::Paused => "filled-pause",
                                        Playback::Failed(_) => "circle-alert",
                                        Playback::Stopped => "filled-play",
                                    }
                                } else {
                                    "filled-play"
                                },
                                16.,
                                if active { 0xffffff } else { c.text },
                            )),
                    ),
            );
        }
        let secondary = if active { 0xffffff } else { c.secondary };
        let mut title = div()
            .min_w_0()
            .flex_1()
            .when(songs, |s| s.truncate())
            .child(t.title.clone());
        if stacked {
            title = title.py_1().flex().flex_col();
            if !artist || self.artist.as_deref() != Some(t.artist.as_str()) {
                title = title.child(
                    div()
                        .text_size(px(12. * self.text_scale))
                        .text_color(rgb(secondary))
                        .child(t.artist.clone()),
                );
            }
            if needs_host {
                title = title.child(
                    div()
                        .text_xs()
                        .text_color(rgb(secondary))
                        .child(tr.needs_connection),
                );
            }
        }
        line = line.child(title);
        if !stacked {
            line = line.child(
                div()
                    .w(relative(
                        if self.local() && matches!(self.page, Page::Album(_)) {
                            0.4
                        } else {
                            0.24
                        },
                    ))
                    .text_size(px(13.))
                    .text_color(rgb(secondary))
                    .when(songs, |s| s.truncate())
                    .child(t.artist.clone()),
            );
        }
        if songs && self.width >= 640. {
            line = line.child(
                div()
                    .w(relative(0.27))
                    .text_color(rgb(secondary))
                    .truncate()
                    .child(t.album.clone()),
            );
        }
        line = line.child(
            div()
                .w(px(if compact_artist { 36. } else { 52. }))
                .flex_none()
                .text_size(px(12.))
                .text_color(rgb(secondary))
                .text_right()
                .child(t.seconds.map(time).unwrap_or_default()),
        );
        if !t.available {
            line = line.child(div().text_xs().child(tr.track_unavailable));
        } else {
            let track = t.clone();
            let state = if saved {
                Some("circle-check")
            } else if transferring {
                Some("activity")
            } else if failed {
                Some("circle-alert")
            } else if pending {
                Some("clock")
            } else {
                None
            };
            let wide_status = self.offline && !songs && !stacked;
            line = line
                .child(
                    div()
                        .w(px(if wide_status { 72. } else { 20. }))
                        .flex_none()
                        .flex()
                        .justify_end()
                        .when_some(state, |s, symbol| {
                            s.child(icon(
                                symbol,
                                18.,
                                if active {
                                    0xffffff
                                } else if saved || transferring {
                                    c.accent
                                } else {
                                    c.secondary
                                },
                            ))
                        })
                        .when(needs_host && wide_status && state.is_none(), |s| {
                            s.child(div().text_xs().child(tr.needs_connection))
                        }),
                )
                .child(
                    button(("options", index), (tr.track_menu)(&t.title, status))
                        .size(px(32.))
                        .rounded_full()
                        .child(icon("dots", 20., if active { 0xffffff } else { c.text }))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            cx.stop_propagation();
                            this.popup = Some(actions::Popup::Track(Box::new(track.clone())));
                            cx.notify();
                        })),
                );
        }
        if self.page == Page::Now {
            if current {
                line = line.child(div().w(px(36.)).flex_none());
            } else {
                line = line.child(
                    button(("delete", index), tr.remove_from_queue)
                        .h(px(32.))
                        .w(px(36.))
                        .text_xs()
                        .text_color(rgb(c.accent))
                        .child(tr.remove)
                        .on_click(cx.listener(move |this, _, _, cx| {
                            cx.stop_propagation();
                            this.queue.edit(index, None);
                            this.rebuild_in_place();
                            cx.notify();
                        })),
                );
            }
            line = line
                .child(
                    div()
                        .id(("handle", index))
                        .size(px(32.))
                        .flex_none()
                        .flex()
                        .items_center()
                        .justify_center()
                        .cursor_move()
                        .child(icon("list", 18., secondary))
                        .on_click(|_, _, cx| cx.stop_propagation())
                        .on_drag(
                            queue::DragTrack(index, t.title.clone()),
                            |drag, _, _, cx| cx.new(|_| drag.clone()),
                        ),
                )
                .drag_over::<queue::DragTrack>(|s, _, _, _| s.border_t_2().border_color(rgb(BLUE)))
                .on_drop(cx.listener(move |this, drag: &queue::DragTrack, _, cx| {
                    this.queue.edit(drag.0, Some(index));
                    this.rebuild_in_place();
                    cx.notify();
                }));
        }
        line = line.on_click(cx.listener(move |this, _, w, cx| {
            w.focus(&this.focus, cx);
            this.selected = row;
            this.activate(tracks.clone(), index);
            cx.notify();
        }));
        if songs || artist {
            line.into_any_element()
        } else {
            div()
                .w_full()
                .when(stacked, |s| s.px_4())
                .when(!stacked, |s| s.px_8())
                .child(line)
                .into_any_element()
        }
    }
}
