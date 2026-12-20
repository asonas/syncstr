use super::*;
impl Reader {
    pub(super) fn start(&mut self, tracks: Arc<[Track]>, index: usize, shuffle: bool) {
        let mut selected = 0;
        let tracks = if !self.offline && tracks.iter().all(|t| t.available) {
            selected = index;
            tracks
        } else {
            let mut playable = Vec::new();
            for (i, t) in tracks.iter().enumerate() {
                if !t.available || (self.offline && !self.saved(t)) {
                    continue;
                }
                if i == index {
                    selected = playable.len();
                }
                playable.push(t.clone());
            }
            playable.into()
        };
        if tracks.is_empty() {
            self.message = crate::i18n::strings().nothing_to_play.into();
            return;
        }
        self.queue = queue::Queue::new(tracks, selected, shuffle);
        self.play_at(self.queue.current);
    }
    pub(super) fn play_at(&mut self, i: usize) {
        let Some(t) = self.queue.tracks.get(i) else {
            return;
        };
        self.queue.current = i;
        self.playback = Playback::Preparing;
        self.seconds = 0;
        self.lyrics = None;
        self.duration = t.seconds.unwrap_or(0);
        self.message.clear();
        self.ticket = Some(self.service.play(t.clone()));
        // Playback preempts the serial transfer worker. Continue the unfinished pins afterwards.
        if let Some(job) = &self.saving {
            self.service.send(Command::Save(job.clone()));
        }
        if self.page == Page::Now {
            self.rebuild_in_place();
        }
    }
    pub(super) fn stop(&mut self) {
        if matches!(self.playback, Playback::Preparing) {
            self.service.cancel();
            if let Some(job) = &self.saving {
                self.service.send(Command::Save(job.clone()));
            } else {
                self.busy = false;
            }
        }
        self.service.stop();
        self.playback = Playback::Stopped;
        self.ticket = None;
        self.seconds = 0;
    }
    pub(super) fn advance(&mut self, next: bool) {
        let len = self.queue.tracks.len();
        for step in 1..=len {
            let index = (self.queue.current + if next { step } else { len - step }) % len;
            if !self.offline || self.saved(&self.queue.tracks[index]) {
                self.play_at(index);
                return;
            }
        }
        self.message = crate::i18n::strings().no_saved_to_play.into();
    }
    pub(super) fn toggle(&mut self) {
        match self.playback {
            Playback::Preparing => self.stop(),
            Playback::Playing => self.service.pause(),
            Playback::Paused => self.service.resume(),
            _ => self.play_at(self.queue.current),
        }
    }
    pub(super) fn activate(&mut self, tracks: Arc<[Track]>, index: usize) {
        let t = &tracks[index];
        if !t.available {
            self.message = crate::i18n::strings().version_unavailable.into();
        } else if self.is_current(t, index) {
            self.toggle();
        } else if self.offline && !self.saved(t) {
            self.message = crate::i18n::strings().not_saved_hint.into();
        } else if self.page == Page::Now {
            self.play_at(index);
        } else {
            self.start(tracks, index, false);
        }
    }
    pub(super) fn is_current(&self, t: &Track, index: usize) -> bool {
        self.queue
            .tracks
            .get(self.queue.current)
            .is_some_and(|now| match self.page {
                Page::Now => index == self.queue.current,
                Page::Playlist(_) => now.id == t.id && now.hash == t.hash,
                _ => now.logical_id == t.logical_id && now.hash == t.hash,
            })
    }
    pub(super) fn transport(&self, full: bool, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let mut controls = div().flex().flex_none().items_center().gap_2();
        let preparing = matches!(self.playback, Playback::Preparing);
        if full {
            let shuffled = self.queue.shuffled();
            controls = controls.child(
                button("shuffle-queue", tr.shuffle)
                    .size(px(40.))
                    .rounded_full()
                    .aria_selected(shuffled)
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(
                        div()
                            .font_family("Segoe Fluent Icons")
                            .text_size(px(20.))
                            .text_color(rgb(if shuffled { c.accent } else { c.text }))
                            .child("\u{e8b1}"),
                    )
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.queue.shuffle(true);
                        this.rebuild_in_place();
                        cx.notify();
                    })),
            );
        }
        for (i, symbol, label) in [
            (0, "filled-skip-back", tr.previous_track),
            (
                1,
                if matches!(self.playback, Playback::Playing) {
                    "filled-pause"
                } else {
                    "filled-play"
                },
                if preparing {
                    tr.cancel_preparing
                } else if matches!(self.playback, Playback::Playing) {
                    tr.pause
                } else {
                    tr.play
                },
            ),
            (2, "filled-skip-forward", tr.next_track),
        ] {
            controls = controls.child(
                button(("transport", i as usize), label)
                    .size(px(if full { 40. } else { 32. }))
                    .rounded_full()
                    .hover(|s| s.bg(rgb(c.control)))
                    .when(i == 1 && preparing, |s| {
                        s.child(div().size(px(14.)).rounded_sm().bg(rgb(c.text)))
                    })
                    .when(i != 1 || !preparing, |s| {
                        s.child(icon(symbol, if i == 1 { 24. } else { 20. }, c.text))
                    })
                    .on_click(cx.listener(move |this, _, _, cx| {
                        if i == 1 {
                            this.toggle()
                        } else {
                            this.advance(i == 2)
                        }
                        cx.notify();
                    })),
            );
        }
        if full {
            controls = controls.child(
                button(
                    "repeat",
                    [tr.repeat_off, tr.repeat_all, tr.repeat_one][self.repeat as usize],
                )
                .relative()
                .size(px(40.))
                .rounded_full()
                .hover(|s| s.bg(rgb(c.control)))
                .when(self.repeat != 0, |s| s.text_color(rgb(c.accent)))
                .child(icon(
                    "repeat",
                    20.,
                    if self.repeat != 0 { c.accent } else { c.text },
                ))
                .when(self.repeat == 2, |s| {
                    s.child(div().absolute().right_0().top_0().text_xs().child("1"))
                })
                .on_click(cx.listener(|this, _, _, cx| {
                    this.repeat = (this.repeat + 1) % 3;
                    cx.notify()
                })),
            );
        }
        controls.into_any_element()
    }
    pub(super) fn seek(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let fraction = (self.seconds as f32 / self.duration.max(1) as f32).min(1.);
        let view = cx.entity();
        div()
            .w_full()
            .min_w_0()
            .flex()
            .flex_col()
            .child(
                div()
                    .flex()
                    .justify_between()
                    .text_size(px(12.))
                    .text_color(rgb(c.secondary))
                    .child(time(self.seconds))
                    .child(format!(
                        "−{}",
                        time(self.duration.saturating_sub(self.seconds))
                    )),
            )
            .child(
                div()
                    .id("seek")
                    .relative()
                    .h(px(16.))
                    .w_full()
                    .flex()
                    .items_center()
                    .cursor_pointer()
                    .child(
                        gpui::canvas(
                            move |bounds, _, cx| {
                                view.update(cx, |this, _| this.seek_bounds = bounds)
                            },
                            |_, _, _, _| {},
                        )
                        .absolute()
                        .size_full(),
                    )
                    .child(
                        div()
                            .h(px(4.))
                            .w_full()
                            .rounded_full()
                            .bg(rgb(c.control))
                            .child(
                                div()
                                    .bg(rgb(c.accent))
                                    .rounded_full()
                                    .h_full()
                                    .w(relative(fraction)),
                            ),
                    )
                    .on_click(cx.listener(|this, e: &gpui::ClickEvent, _, _| {
                        let bounds = this.seek_bounds;
                        if bounds.size.width > px(0.) {
                            let fraction = ((e.position().x - bounds.left()).to_f64()
                                / bounds.size.width.to_f64())
                            .clamp(0., 1.);
                            this.service.seek(fraction * this.duration as f64);
                        }
                    })),
            )
            .into_any_element()
    }
    pub(super) fn full_controls(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let tr = crate::i18n::strings();
        let mut group = div().w_full().flex().flex_col().gap_2();
        let mut options =
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .gap_2()
                .child(icon("volume", 18., c.secondary));
        for (label, delta) in [(tr.volume_down, -5), (tr.volume_up, 5)] {
            options = options.child(
                button(label, label)
                    .size(px(28.))
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(if delta < 0 { "−" } else { "＋" })
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.volume = (i32::from(this.volume) + delta).clamp(0, 100) as u8;
                        this.service.volume(f64::from(this.volume) / 100.);
                        cx.notify()
                    })),
            );
            if delta < 0 {
                options = options.child(
                    div()
                        .text_xs()
                        .w(px(36.))
                        .text_center()
                        .child(format!("{}%", self.volume)),
                );
            }
        }
        options = options
            .child(
                button("output", tr.choose_output)
                    .h(px(32.))
                    .px_2()
                    .text_color(rgb(c.accent))
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(tr.output)
                    .on_click(|_, _, cx| cx.open_url("ms-settings:sound")),
            )
            .child(
                button("lyrics", tr.lyrics)
                    .h(px(32.))
                    .px_2()
                    .text_color(rgb(c.accent))
                    .when(self.show_lyrics, |s| s.bg(rgb(c.control)))
                    .child(tr.lyrics)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_lyrics = true;
                        this.rebuild();
                        cx.notify()
                    })),
            )
            .child(
                button("queue", tr.playback_queue)
                    .h(px(32.))
                    .px_2()
                    .text_color(rgb(c.accent))
                    .when(!self.show_lyrics, |s| s.bg(rgb(c.control)))
                    .child(tr.queue)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_lyrics = false;
                        this.rebuild();
                        cx.notify()
                    })),
            );
        group = group
            .child(self.seek(cx))
            .child(self.transport(true, cx))
            .child(options);
        if let Playback::Failed(reason) = &self.playback {
            group = group
                .child(div().text_color(rgb(c.secondary)).child(reason.clone()))
                .child(
                    div()
                        .flex()
                        .gap_4()
                        .child(
                            button("retry", tr.retry)
                                .text_color(rgb(c.accent))
                                .child(tr.retry)
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.play_at(this.queue.current);
                                    cx.notify()
                                })),
                        )
                        .when(!self.local(), |s| {
                            s.child(
                                button("open-saved", tr.choose_saved_track)
                                    .text_color(rgb(c.accent))
                                    .child(tr.choose_saved_track)
                                    .on_click(cx.listener(|this, _, w, cx| {
                                        this.navigate(Page::Saved, w, cx)
                                    })),
                            )
                        }),
                );
        } else if matches!(self.playback, Playback::Preparing) {
            group = group.child(
                button("cancel-play", tr.cancel_preparing)
                    .justify_start()
                    .text_color(rgb(c.accent))
                    .child(tr.fetching_audio)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.stop();
                        cx.notify()
                    })),
            );
        }
        group.into_any_element()
    }
    pub(super) fn mini(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let queue = self.queue.tracks.clone();
        let t = &queue[self.queue.current];
        let info = match self.playback {
            Playback::Failed(_) => crate::i18n::strings().mini_failed.to_owned(),
            Playback::Preparing => crate::i18n::strings().mini_preparing.to_owned(),
            _ => t.artist.clone(),
        };
        let c = self.palette;
        let wide = self.width >= 640. && !self.compact;
        let width = (self.width - 40.).min(if self.compact { 456. } else { 704. });
        div()
            .id("player")
            .absolute()
            .bottom(px(20.))
            .left(px((self.width - width) / 2.))
            .occlude()
            .h(px(if self.compact { 56. } else { 72. }))
            .w(px(width))
            .flex()
            .items_center()
            .px_4()
            .gap_4()
            .bg(rgb(c.sidebar))
            .border_1()
            .border_color(rgb(c.border))
            .rounded_full()
            .shadow_md()
            .child(
                button(
                    "now",
                    format!("{} — {} · {}", t.title, t.artist, self.playback.label()),
                )
                .gap_2()
                .justify_start()
                .min_w_0()
                .when(wide, |s| s.w(px(232.)))
                .when(!wide, |s| s.flex_1())
                .child(self.art(t.cover.as_deref(), 40.))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .child(
                            div()
                                .truncate()
                                .font_weight(FontWeight::SEMIBOLD)
                                .child(t.title.clone()),
                        )
                        .child(
                            div()
                                .truncate()
                                .text_size(px(12.))
                                .text_color(rgb(if matches!(self.playback, Playback::Failed(_)) {
                                    c.accent
                                } else {
                                    c.secondary
                                }))
                                .child(info),
                        ),
                )
                .on_click(cx.listener(|this, _, w, cx| this.navigate(Page::Now, w, cx))),
            )
            .child(self.transport(false, cx))
            .when(wide, |s| {
                s.child(div().flex_1().min_w_0().child(self.seek(cx)))
            })
            .into_any_element()
    }
}
