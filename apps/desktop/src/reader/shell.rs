use super::*;

impl Reader {
    fn sidebar(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let section = |s: &'static str| {
            div()
                .text_size(px(12.))
                .font_weight(FontWeight::SEMIBOLD)
                .px_2()
                .mt_4()
                .mb_1()
                .text_color(rgb(c.secondary))
                .child(s)
        };
        let row = |id: SharedString, label: String, symbol, active, depth: usize| {
            button(id, label.clone())
                .w_full()
                .h(px(32.))
                .my(px(2.))
                .px_2()
                .pl(px(8. + 16. * depth.min(6) as f32))
                .justify_start()
                .gap_2()
                .aria_selected(active)
                .when(active, |r| {
                    r.bg(rgb(c.surface))
                        .text_color(rgb(c.accent))
                        .font_weight(FontWeight::SEMIBOLD)
                })
                .when(!active, |r| r.hover(|s| s.bg(rgb(c.control))))
                .when(symbol == "favorite", |s| {
                    s.child(
                        div()
                            .w(px(20.))
                            .text_center()
                            .font_family("Segoe Fluent Icons")
                            .text_size(px(18.))
                            .child("\u{e734}"),
                    )
                })
                .when(symbol != "favorite", |s| {
                    s.child(icon(symbol, 20., if active { c.accent } else { c.text }))
                })
                .child(div().flex_1().min_w_0().truncate().child(label))
        };
        let active = if self.page == Page::Settings {
            &self.page
        } else {
            self.history.first().map(|h| &h.0).unwrap_or(&self.page)
        };
        let mut menu = div()
            .id("sidebar-items")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .px_2()
            .pt(px(if self.local() { 48. } else { 16. }));
        if self.local() {
            menu = menu.child(section(tr.sidebar_library)).child(
                row(
                    "recent".into(),
                    tr.recently_added.into(),
                    "clock",
                    *active == Page::Recent,
                    0,
                )
                .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::Recent, w, cx))),
            );
        }
        for (page, name, symbol) in [
            (Page::Home, tr.sidebar_library, "folder"),
            (Page::Favorites, tr.favorites, "favorite"),
            (Page::Saved, tr.saved_on_device, "cloud-download"),
            (Page::History, tr.recently_played, "clock"),
            (Page::Albums, tr.albums, "layers"),
            (Page::Artists, tr.artists, "users"),
            (Page::Songs, tr.songs, "music"),
            (Page::Hidden, tr.hidden_albums, "eye-off"),
        ] {
            if self.local()
                && matches!(
                    page,
                    Page::Saved | Page::Home | Page::Favorites | Page::History
                )
            {
                continue;
            }
            menu = menu.child(
                row(symbol.into(), name.to_string(), symbol, *active == page, 0).on_click(
                    cx.listener(move |this, _, w, cx| this.navigate(page.clone(), w, cx)),
                ),
            );
        }
        if self.local() {
            menu = menu
                .child(section(tr.this_pc))
                .child(
                    button("settings", tr.library_settings)
                        .w_full()
                        .h(px(32.))
                        .px_2()
                        .gap_2()
                        .hover(|s| s.bg(rgb(c.control)))
                        .child(icon("folder", 20., c.accent))
                        .child(div().flex_1().min_w_0().truncate().child(self.name.clone()))
                        .child(icon("settings", 20., c.secondary))
                        .on_click(
                            cx.listener(|this, _, w, cx| this.navigate(Page::Settings, w, cx)),
                        ),
                )
                .child(
                    row(
                        "favorites".into(),
                        tr.favorites.into(),
                        "favorite",
                        *active == Page::Favorites,
                        0,
                    )
                    .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::Favorites, w, cx))),
                )
                .child(
                    row(
                        "listening-history".into(),
                        tr.recently_played.into(),
                        "clock",
                        *active == Page::History,
                        0,
                    )
                    .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::History, w, cx))),
                );
        }
        if !self.library.playlists.is_empty() {
            menu = menu.child(section(tr.playlists));
            let mut stack = vec![(None::<usize>, 0)];
            let mut seen = HashSet::new();
            while let Some((parent, depth)) = stack.pop() {
                if let Some(id) = parent {
                    let p = &self.library.playlists[id];
                    if !seen.insert(id) {
                        continue;
                    }
                    let key = p.id.clone();
                    let folder = p.folder;
                    let expanded = self.expanded.contains(&key);
                    let mut entry = row(
                        format!("playlist-{key}").into(),
                        p.name.clone(),
                        if folder { "folder" } else { "list" },
                        *active == Page::Playlist(key.clone()),
                        depth,
                    );
                    if folder {
                        let arrow = icon("chevron-right", 16., c.secondary).when(expanded, |i| {
                            i.with_transformation(gpui::Transformation::rotate(gpui::radians(
                                std::f32::consts::FRAC_PI_2,
                            )))
                        });
                        entry = entry.child(arrow);
                    }
                    menu = menu.child(entry.on_click(cx.listener(move |this, _, w, cx| {
                        if folder {
                            if !this.expanded.remove(&key) {
                                this.expanded.insert(key.clone());
                            }
                            cx.notify();
                        } else {
                            this.navigate(Page::Playlist(key.clone()), w, cx)
                        }
                    })));
                    if !folder || !expanded {
                        continue;
                    }
                }
                let key = parent.map(|id| self.library.playlists[id].id.as_str());
                for (i, p) in self.library.playlists.iter().enumerate().rev() {
                    if p.parent.as_deref() == key {
                        stack.push((Some(i), depth + usize::from(parent.is_some())))
                    }
                }
            }
        }
        div()
            .w(px(SIDE))
            .flex_none()
            .h_full()
            .flex()
            .flex_col()
            .bg(rgb(c.sidebar))
            .border_r_1()
            .border_color(rgb(c.border))
            .child(menu)
            .child(
                div()
                    .px_2()
                    .py_2()
                    .border_t_1()
                    .border_color(rgb(c.border))
                    .child(
                        row(
                            "refresh".into(),
                            tr.refresh_library.into(),
                            "refresh",
                            false,
                            0,
                        )
                        .when(self.busy, |r| r.opacity(0.5))
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.command(Command::Refresh);
                            cx.notify()
                        })),
                    )
                    .when(!self.local(), |s| {
                        s.child(
                            row(
                                "settings".into(),
                                tr.settings.into(),
                                "settings",
                                self.page == Page::Settings,
                                0,
                            )
                            .on_click(
                                cx.listener(|this, _, w, cx| this.navigate(Page::Settings, w, cx)),
                            ),
                        )
                    }),
            )
            .into_any_element()
    }
    fn toolbar(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let mut bar = div()
            .h(px(52.))
            .flex_none()
            .flex()
            .items_center()
            .gap_2()
            .px_2();
        if !self.history.is_empty() {
            bar = bar.child(
                button("back", tr.back)
                    .size(px(36.))
                    .rounded_full()
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(icon("chevron-left", 20., c.text))
                    .on_click(cx.listener(|this, _, w, cx| this.back(w, cx))),
            );
        }
        bar = bar.child(div().flex_1());
        if matches!(self.page, Page::Albums | Page::Hidden | Page::Saved) {
            bar = bar.child(
                button("sort", tr.sort)
                    .size(px(36.))
                    .rounded_full()
                    .bg(rgb(c.control))
                    .child(icon("album-sort", 20., c.text))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.sort_menu = !this.sort_menu;
                        cx.notify()
                    })),
            );
        }
        if self.page == Page::Home {
            bar = bar.child(
                button("history", tr.recently_played)
                    .size(px(36.))
                    .rounded_full()
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(icon("clock", 20., c.accent))
                    .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::History, w, cx))),
            );
        }
        if self.page != Page::Settings && !self.show_lyrics {
            bar = bar.child(
                div()
                    .relative()
                    .w(px(240.))
                    .child(self.search.clone())
                    .child(
                        div()
                            .absolute()
                            .left(px(12.))
                            .top(px(10.))
                            .text_color(rgb(c.secondary))
                            .child(icon("search", 16., c.secondary)),
                    ),
            );
        }
        bar.into_any_element()
    }

    fn sort_options(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let mut menu = div()
            .id("sort-options")
            .absolute()
            .right(px(256.))
            .top(px(48.))
            .w(px(176.))
            .bg(rgb(c.control))
            .p_2()
            .rounded_lg()
            .shadow_md()
            .occlude()
            .on_mouse_down_out(cx.listener(|this, _, _, cx| {
                this.sort_menu = false;
                cx.notify()
            }));
        for (i, label) in [
            tr.column_title,
            tr.column_artist,
            tr.ascending,
            tr.descending,
        ]
        .into_iter()
        .enumerate()
        {
            if i % 2 == 0 {
                menu = menu.child(
                    div()
                        .text_xs()
                        .text_color(rgb(c.secondary))
                        .p_2()
                        .child(if i == 0 { tr.sort_by } else { tr.sort_order }),
                );
            }
            let checked = [
                !self.by_artist,
                self.by_artist,
                !self.descending,
                self.descending,
            ][i];
            menu = menu.child(
                button(("sort-item", i), label)
                    .w_full()
                    .justify_start()
                    .gap_2()
                    .px_2()
                    .h(px(32.))
                    .hover(|s| s.bg(rgb(c.surface)))
                    .child(
                        div()
                            .w(px(16.))
                            .when(checked, |s| s.child(icon("circle-check", 16., c.accent))),
                    )
                    .child(label)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        if i < 2 {
                            this.by_artist = i == 1
                        } else {
                            this.descending = i == 3
                        }
                        this.sort_menu = false;
                        this.rebuild();
                        cx.notify();
                    })),
            );
        }
        menu.into_any_element()
    }

    fn step(&mut self, amount: isize, window: &Window, cx: &mut Context<Self>) {
        let end = self.rows.len().saturating_sub(2);
        if self.rows.is_empty() {
            return;
        }
        let ix = self
            .selected
            .unwrap_or(0)
            .saturating_add_signed(amount)
            .min(end);
        self.selected = Some(ix);
        // Offscreen rows in a variable-height GPUI list may not have been measured yet.
        if ix == 0 {
            self.list.scroll_to(ListOffset::default());
        } else if ix == end {
            self.list.scroll_to_end();
        } else {
            let inset = if self.queue.tracks.is_empty() || self.page == Page::Now {
                0.
            } else {
                100.
            };
            let bottom = window.viewport_size().height - px(inset);
            match self.list.bounds_for_item(ix) {
                Some(bounds) if bounds.bottom() <= bottom => self.list.scroll_to_reveal_item(ix),
                _ => self.list.scroll_to(ListOffset {
                    item_ix: ix,
                    offset_in_item: px(0.),
                }),
            }
        }
        cx.notify();
    }
}

impl Render for Reader {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let tr = crate::i18n::strings();
        let setup = self.library.id.is_empty()
            || self.page == Page::Settings
            || !matches!(self.setup, Setup::Start);
        let width = window.viewport_size().width.to_f64() as f32 - SIDE;
        let height = window.viewport_size().height.to_f64() as f32;
        self.palette = Palette::for_window(window);
        let c = self.palette;
        if width != self.width {
            let prev = self.list.logical_scroll_top();
            self.width = width;
            self.columns = if self.text_scale >= 1.5 {
                1
            } else {
                (((width - 44.) / 200.) as usize).max(2)
            };
            self.rebuild();
            if prev.item_ix < self.rows.len() {
                self.list.scroll_to(prev);
            }
        }
        let mut root = div()
            .id("desktop")
            .relative()
            .key_context("Desktop")
            .size_full()
            .flex()
            .role(Role::Application)
            .aria_label(crate::i18n::strings().app_title)
            .text_size(px(14.))
            .line_height(px(20.))
            .text_color(rgb(c.text))
            .bg(rgb(c.surface))
            .on_action(cx.listener(|_, _: &Tab, w, cx| w.focus_next(cx)))
            .on_action(cx.listener(|_, _: &PreviousTab, w, cx| w.focus_prev(cx)))
            .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, w, cx| {
                if event.keystroke.key == "enter"
                    && this.address.read(cx).focus.is_focused(w)
                    && matches!(this.setup, Setup::Address)
                {
                    this.connect(cx)
                }
                if event.keystroke.key == "escape" {
                    if !matches!(this.setup, Setup::Start) || this.page == Page::Settings {
                        this.close_setup(w, cx);
                    } else if this.popup.take().is_some() {
                        cx.notify();
                    } else if this.sort_menu {
                        this.sort_menu = false;
                        cx.notify()
                    } else if !this.history.is_empty() {
                        this.back(w, cx)
                    }
                }
            }));
        if setup {
            return root
                .track_focus(&self.focus)
                .child(self.onboarding(height, cx));
        }
        let mut content = div()
            .relative()
            .flex_1()
            .min_w_0()
            .h_full()
            .flex()
            .flex_col();
        root = root.child(self.sidebar(cx));
        content = content.child(self.toolbar(cx));
        if (self.busy && !matches!(self.playback, Playback::Preparing)) || !self.message.is_empty()
        {
            let label = if let Some(job) = &self.saving {
                (tr.cancel_save)(job.scope)
            } else if self.busy {
                tr.cancel
            } else {
                tr.close
            };
            content = content.child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .px_4()
                    .py_1()
                    .bg(rgb(c.control))
                    .child(div().flex_1().min_w_0().truncate().child(
                        if let Some(job) = &self.saving {
                            let count = job
                                .pins
                                .iter()
                                .filter(|p| self.saves.saved.contains(*p))
                                .count();
                            (tr.saving_status)(job.scope, count, job.pins.len())
                        } else if self.message.is_empty() {
                            tr.loading.into()
                        } else {
                            self.message.clone()
                        },
                    ))
                    .child(
                        button("cancel", label)
                            .px_2()
                            .text_color(rgb(c.accent))
                            .child(label)
                            .on_click(cx.listener(|this, _, _, cx| {
                                if this.busy {
                                    this.cancel_transfer()
                                } else {
                                    this.message.clear()
                                }
                                cx.notify();
                            })),
                    ),
            );
        }
        {
            let page_step =
                ((height - 100.) / if self.page == Page::Songs { 32. } else { 48. }) as isize;
            let mut body = div().flex_1().min_h_0().flex().overflow_hidden();
            if self.page == Page::Artists {
                body = body.child(self.artist_browser(cx))
            }
            let mut list_area = div()
                .id("tracks")
                .text_size(px(14. * self.text_scale))
                .line_height(px(20. * self.text_scale))
                .key_context("Tracks")
                .track_focus(&self.focus)
                .tab_stop(true)
                .flex_1()
                .min_w_0()
                .flex()
                .flex_col()
                .role(Role::ListBox)
                .aria_label(self.page.search())
                .aria_size_of_set(self.rows.len().saturating_sub(1))
                .on_action(cx.listener(|this, _: &Up, w, cx| this.step(-1, w, cx)))
                .on_action(cx.listener(|this, _: &Down, w, cx| this.step(1, w, cx)))
                .on_action(cx.listener(move |this, _: &PageUp, w, cx| this.step(-page_step, w, cx)))
                .on_action(
                    cx.listener(move |this, _: &PageDown, w, cx| this.step(page_step, w, cx)),
                )
                .on_action(cx.listener(|this, _: &First, w, cx| this.step(isize::MIN, w, cx)))
                .on_action(cx.listener(|this, _: &Last, w, cx| this.step(isize::MAX, w, cx)))
                .on_key_down(cx.listener(|this, e: &gpui::KeyDownEvent, w, cx| {
                    if this.popup.is_some() || !this.focus.is_focused(w) {
                        return;
                    }
                    match e.keystroke.key.as_str() {
                        "enter" => {
                            if let Some(Row::Track(i)) = this.rows.get(this.selected.unwrap_or(0))
                                && this.tracks[*i].available
                            {
                                this.activate(this.tracks.clone(), *i);
                                cx.notify()
                            }
                        }
                        "space" if !e.keystroke.modifiers.alt => {
                            this.toggle();
                            cx.notify()
                        }
                        _ => {}
                    }
                }));
            if self.page == Page::Artists && !self.rows.is_empty() {
                list_area = list_area.child(self.artist_header(cx));
            }
            if self.page == Page::Songs {
                list_area = list_area.child(self.headings())
            }
            if self.rows.is_empty() {
                list_area = list_area.child(
                    div()
                        .size_full()
                        .flex()
                        .items_center()
                        .justify_center()
                        .text_color(rgb(c.secondary))
                        .child(if self.page == Page::Artists && !self.artists.is_empty() {
                            tr.choose_artist
                        } else if !self.query.is_empty() {
                            tr.no_results_hint
                        } else if self.library.albums.is_empty() {
                            tr.add_music_to_host
                        } else {
                            match self.page {
                                Page::Home | Page::Albums => tr.no_albums,
                                Page::Favorites => tr.favorites_empty,
                                Page::Saved => tr.saved_empty,
                                Page::History => tr.history_empty,
                                _ => tr.nothing_here,
                            }
                        })
                        .when(self.library.albums.is_empty() && !self.busy, |s| {
                            s.flex_col().gap_4().child(
                                button("empty-refresh", tr.refresh_library)
                                    .px_4()
                                    .h(px(36.))
                                    .bg(rgb(BLUE))
                                    .text_color(rgb(0xffffff))
                                    .child(tr.refresh_library)
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.command(Command::Refresh);
                                        cx.notify();
                                    })),
                            )
                        }),
                );
            } else {
                list_area = list_area.child(
                    gpui::list(
                        self.list.clone(),
                        cx.processor(|this, i, _, cx| this.row(i, cx)),
                    )
                    .flex_1()
                    .w_full(),
                );
            }
            content = content.child(body.child(list_area));
            if !self.queue.tracks.is_empty() && self.page != Page::Now {
                content = content.child(self.mini(cx));
            }
            if self.sort_menu {
                content = content.child(self.sort_options(cx));
            }
        }
        root.child(content)
            .when_some(self.popup.as_ref(), |root, popup| {
                root.child(self.popup(popup, cx))
            })
    }
}
