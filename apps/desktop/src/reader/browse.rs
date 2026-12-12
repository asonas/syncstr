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
            .when(!self.queue.is_empty(), |s| s.pb(px(100.)))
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
    pub(super) fn row(&mut self, i: usize, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let lib = self.library.clone();
        let Some(row) = self.rows.get(i) else {
            return div().into_any_element();
        };
        match row {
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
                    .when(i == 0, |s| s.pt_8());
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
                                    .truncate()
                                    .child(album.title.clone()),
                            )
                            .child(
                                div()
                                    .w_full()
                                    .text_size(px(12.))
                                    .text_color(rgb(c.secondary))
                                    .truncate()
                                    .child(album.artist.clone()),
                            )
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
                                    .truncate()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_lg()
                                    .child(album.title.clone()),
                            )
                            .child(
                                button(("artist-play", index), "再生")
                                    .h(px(36.))
                                    .w(px(112.))
                                    .bg(rgb(BLUE))
                                    .text_color(rgb(0xffffff))
                                    .gap_2()
                                    .child(icon("filled-play", 16., 0xffffff))
                                    .child("再生")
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
                    .when(!self.tracks.is_empty(), |s| {
                        s.child(if count == 0 {
                            "検索結果がありません".to_string()
                        } else if self.query.is_empty() && duration > 0 {
                            format!("{count}曲 / {}分", duration.div_ceil(60))
                        } else {
                            format!("{count}曲")
                        })
                    })
                    .into_any_element()
            }
        }
    }
    fn detail(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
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
                        "プレイリストが競合しています".into()
                    } else {
                        String::new()
                    },
                    cover,
                )
            }
            Page::Now => {
                let Some(t) = tracks.get(self.current) else {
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
        let mut metadata = div()
            .min_w_0()
            .flex()
            .flex_col()
            .gap_2()
            .when(wide, |s| s.flex_1().h(px(size)).pt(px(48.)))
            .when(!wide, |s| s.items_center().w_full())
            .child(
                div()
                    .w_full()
                    .when(!wide, |s| s.text_center())
                    .truncate()
                    .text_size(px(if wide { 28. } else { 22. }))
                    .line_height(px(36.))
                    .font_weight(FontWeight::BOLD)
                    .child(title),
            )
            .when(!artist.is_empty(), |s| {
                s.child(
                    div()
                        .max_w_full()
                        .truncate()
                        .text_color(rgb(c.accent))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_size(px(20.))
                        .line_height(px(26.))
                        .child(artist),
                )
            })
            .when(!now, |s| {
                s.child(
                    div()
                        .text_color(rgb(c.secondary))
                        .text_size(px(12.))
                        .child(format!("{}曲", tracks.len())),
                )
            })
            .when(wide, |s| s.child(div().flex_1()));
        if now {
            metadata = metadata
                .child(self.seek(cx))
                .child(self.transport(true, cx));
        } else if let Some(first) = tracks.iter().position(|t| t.available) {
            let play = tracks.clone();
            let shuffle = tracks.clone();
            let all_saved = tracks.iter().filter(|t| t.available).all(|t| self.saved(t));
            metadata = metadata.child(
                div()
                    .flex()
                    .gap_4()
                    .items_center()
                    .child(
                        button("shuffle", "シャッフル再生")
                            .size(px(36.))
                            .rounded_full()
                            .hover(|s| s.bg(rgb(c.control)))
                            .child(
                                div()
                                    .font_family("Segoe Fluent Icons")
                                    .text_size(px(20.))
                                    .child("\u{e8b1}"),
                            )
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.start(shuffle.clone(), first, true);
                                cx.notify()
                            })),
                    )
                    .child(
                        button("play-all", "再生")
                            .gap_2()
                            .w(px(128.))
                            .h(px(36.))
                            .bg(rgb(BLUE))
                            .text_color(rgb(0xffffff))
                            .child(icon("filled-play", 16., 0xffffff))
                            .child("再生")
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.start(play.clone(), first, false);
                                cx.notify()
                            })),
                    )
                    .when(!all_saved, |s| {
                        s.child(
                            button("save-all", "すべての曲を保存")
                                .size(px(36.))
                                .rounded_full()
                                .hover(|s| s.bg(rgb(c.control)))
                                .child(icon("cloud-download", 20., c.text))
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.command(Command::SaveAll(tracks.clone()));
                                    cx.notify()
                                })),
                        )
                    })
                    .when(all_saved, |s| {
                        s.child(
                            div()
                                .size(px(36.))
                                .flex()
                                .items_center()
                                .justify_center()
                                .text_color(rgb(c.accent))
                                .child(icon("circle-check", 20., c.accent)),
                        )
                    }),
            );
        }
        div()
            .w_full()
            .flex()
            .px_8()
            .pb_5()
            .when(wide, |s| s.gap_8())
            .when(!wide, |s| s.flex_col().items_center().gap_4())
            .child(art)
            .child(metadata)
            .into_any_element()
    }
    fn saved(&self, t: &Track) -> bool {
        t.hash.as_ref().is_some_and(|h| {
            self.saves
                .saved
                .contains(&(t.logical_id.clone(), h.clone()))
        })
    }
    pub(super) fn headings(&self) -> AnyElement {
        div()
            .h(px(32.))
            .px_8()
            .gap_2()
            .flex_none()
            .flex()
            .items_center()
            .text_color(rgb(self.palette.secondary))
            .text_size(px(12.))
            .child(div().flex_1().child("タイトル"))
            .child(div().w(relative(0.24)).child("アーティスト"))
            .when(self.width >= 640., |s| {
                s.child(div().w(relative(0.27)).child("アルバム"))
            })
            .child(div().w(px(56.)).text_right().child("時間"))
            .child(div().w(px(32.)))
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
        let songs = self.page == Page::Songs;
        let artist = self.page == Page::Artists;
        let current = self
            .queue
            .get(self.current)
            .is_some_and(|now| now.id == t.id);
        let selected = row.is_some() && row == self.selected;
        let active = current || (selected && self.queue.is_empty());
        let compact_artist = artist && self.width - self.artist_width() < 400.;
        let saved = self.saved(t);
        let pending = t.hash.as_ref().is_some_and(|h| {
            self.saves
                .pending
                .contains(&(t.logical_id.clone(), h.clone()))
        });
        let mut line = div()
            .id(("track", index))
            .group("track")
            .role(Role::ListBoxOption)
            .aria_selected(selected || (current && self.selected.is_none()))
            .when_some(row, |s, i| s.aria_position_in_set(i))
            .when(selected, |s| s.aria_active_descendant())
            .aria_label(format!(
                "{} — {} · {} {}",
                t.title,
                t.artist,
                t.album,
                if !t.available {
                    "利用不可"
                } else if saved {
                    "保存済み"
                } else {
                    ""
                }
            ))
            .accessibility_id(format!("track-{}", t.id))
            .flex()
            .w_full()
            .gap_2()
            .items_center()
            .h(px(if songs { 32. } else { 48. }))
            .overflow_hidden()
            .when(songs, |s| {
                s.px_8()
                    .when(row.unwrap_or(index) % 2 == 1, |r| r.bg(rgb(c.sidebar)))
            })
            .when(!songs, |s| {
                s.px_2()
                    .rounded_md()
                    .border_b_1()
                    .border_color(rgb(c.border))
            })
            .when(active, |s| s.bg(rgb(BLUE)).text_color(rgb(0xffffff)))
            .when(selected && !active, |s| s.bg(rgb(c.control)))
            .when(!active, |s| s.hover(|s| s.bg(rgb(c.control))))
            .when(t.available, |s| s.cursor_pointer())
            .when(!t.available && !active, |s| s.text_color(rgb(c.secondary)));
        if !songs {
            let number = t.number.unwrap_or(index as i64 + 1);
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
                                if current && self.playing {
                                    "filled-pause"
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
        line = line.child(div().min_w_0().flex_1().truncate().child(t.title.clone()));
        if !artist {
            line = line.child(
                div()
                    .w(relative(0.24))
                    .text_size(px(13.))
                    .text_color(rgb(secondary))
                    .truncate()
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
        let label = if saved {
            "保存を解除"
        } else if pending {
            "保存をキャンセル"
        } else {
            "曲を保存"
        };
        if !t.available {
            line = line.child(
                div()
                    .w(px(96.))
                    .text_right()
                    .text_size(px(12.))
                    .child("利用不可"),
            );
        } else {
            let track = t.clone();
            line = line
                .when(!compact_artist, |s| {
                    s.child(
                        div()
                            .w(px(56.))
                            .text_color(rgb(secondary))
                            .text_size(px(12.))
                            .text_right()
                            .child(t.seconds.map(time).unwrap_or_default()),
                    )
                })
                .child(
                    button(("save", index), label)
                        .size(px(32.))
                        .rounded_full()
                        .child(icon(
                            if saved {
                                "circle-check"
                            } else if pending {
                                "circle-alert"
                            } else {
                                "cloud-download"
                            },
                            18.,
                            if active {
                                0xffffff
                            } else if saved {
                                c.accent
                            } else {
                                c.secondary
                            },
                        ))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            cx.stop_propagation();
                            this.command(Command::Track(
                                if saved || pending {
                                    Action::Remove
                                } else {
                                    Action::Save
                                },
                                track.clone(),
                            ));
                            cx.notify();
                        })),
                );
        }
        line = line.on_click(cx.listener(move |this, _, w, cx| {
            w.focus(&this.focus, cx);
            this.selected = row;
            if !tracks[index].available {
                this.message = "このバージョンの音源は利用できません".into()
            } else if current {
                this.toggle()
            } else {
                this.start(tracks.clone(), index, false)
            }
            cx.notify();
        }));
        if songs || artist {
            line.into_any_element()
        } else {
            div().w_full().px_8().child(line).into_any_element()
        }
    }
}
