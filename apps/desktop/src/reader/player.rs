use super::*;
impl Reader {
    pub(super) fn start(&mut self, tracks: Arc<[Track]>, index: usize, shuffle: bool) {
        if !shuffle && tracks.iter().all(|t| t.available) {
            self.queue = tracks;
            self.play_at(index);
            return;
        }
        let mut selected = 0;
        let mut queue = Vec::new();
        for (i, t) in tracks.iter().enumerate() {
            if !t.available {
                continue;
            }
            if i == index {
                selected = queue.len()
            }
            queue.push(t.clone());
        }
        if queue.is_empty() {
            return;
        }
        if shuffle {
            fastrand::shuffle(&mut queue);
            selected = 0
        }
        self.queue = queue.into();
        self.play_at(selected);
    }
    pub(super) fn play_at(&mut self, i: usize) {
        let Some(t) = self.queue.get(i) else { return };
        self.current = i;
        self.playing = false;
        self.seconds = 0;
        self.duration = t.seconds.unwrap_or(0);
        self.message.clear();
        self.service.play(t.clone());
    }
    pub(super) fn advance(&mut self, next: bool) {
        let len = self.queue.len();
        if len == 0 {
            return;
        }
        self.play_at(if next {
            (self.current + 1) % len
        } else {
            (self.current + len - 1) % len
        });
    }
    pub(super) fn toggle(&mut self) {
        if self.playing {
            self.service.pause()
        } else if self.seconds == 0 || self.seconds >= self.duration || !self.message.is_empty() {
            self.play_at(self.current)
        } else {
            self.service.resume()
        }
    }
    pub(super) fn transport(&self, full: bool, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let mut controls = div().flex().flex_none().items_center().gap_2();
        for (i, symbol, label) in [
            (0, "filled-skip-back", "前の曲"),
            (
                1,
                if self.playing {
                    "filled-pause"
                } else {
                    "filled-play"
                },
                if self.playing {
                    "一時停止"
                } else {
                    "再生"
                },
            ),
            (2, "filled-skip-forward", "次の曲"),
        ] {
            controls = controls.child(
                button(("transport", i as usize), label)
                    .size(px(if full { 40. } else { 32. }))
                    .rounded_full()
                    .hover(|s| s.bg(rgb(c.control)))
                    .child(icon(symbol, if i == 1 { 24. } else { 20. }, c.text))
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
                    ["リピートなし", "全曲リピート", "1曲リピート"][self.repeat as usize],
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
    pub(super) fn mini(&mut self, cx: &mut Context<Self>) -> AnyElement {
        let queue = self.queue.clone();
        let t = &queue[self.current];
        let c = self.palette;
        let wide = self.width >= 640.;
        let width = (self.width - 40.).min(704.);
        div()
            .id("player")
            .absolute()
            .bottom(px(20.))
            .left(px((self.width - width) / 2.))
            .occlude()
            .h(px(72.))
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
                button("now", format!("{} — {}", t.title, t.artist))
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
                                    .text_color(rgb(c.secondary))
                                    .child(t.artist.clone()),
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
