use super::*;

pub(super) enum Setup {
    Start,
    Scanning(String, usize, usize),
    Empty(String),
    Address,
    Confirm(String, crate::backend::Info),
    Help,
    Sharing,
}

impl Reader {
    fn choose_folder(&mut self, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        self.message.clear();
        let paths = cx.prompt_for_paths(gpui::PathPromptOptions {
            files: false,
            directories: true,
            multiple: false,
            prompt: Some(crate::i18n::strings().open_folder_prompt.into()),
        });
        cx.spawn(async move |this, cx| {
            let Ok(result) = paths.await else { return };
            let _ = this.update(cx, |this, cx| {
                match result {
                    Ok(Some(mut paths)) => {
                        if let Some(path) = paths.pop() {
                            this.command(Command::Scan(path));
                        }
                    }
                    Ok(None) => {}
                    Err(error) => {
                        this.message =
                            (crate::i18n::strings().folder_pick_failed)(&error.to_string())
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn edit_address(&mut self, w: &mut Window, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        self.message.clear();
        self.setup = Setup::Address;
        w.focus(&self.address.read(cx).focus.clone(), cx);
        cx.notify();
    }

    pub(super) fn connect(&mut self, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        match &self.setup {
            Setup::Confirm(url, info) => {
                self.command(Command::Connect(url.clone(), info.library.clone()))
            }
            Setup::Address => {
                let input = self.address.read(cx).content.clone();
                let input = input.trim();
                let url = if input.contains("://") {
                    input.to_string()
                } else {
                    format!("https://{input}")
                };
                if crate::backend::host::origin(&url).is_err() {
                    self.message = crate::i18n::strings().enter_host_address.into();
                } else {
                    self.command(Command::Check(url));
                }
            }
            _ => return,
        }
        cx.notify();
    }

    pub(super) fn close_setup(&mut self, w: &mut Window, cx: &mut Context<Self>) {
        if matches!(self.setup, Setup::Help) {
            self.edit_address(w, cx);
            return;
        }
        if matches!(self.setup, Setup::Start) && self.page == Page::Settings {
            self.back(w, cx);
            return;
        }
        if self.busy
            && matches!(
                self.setup,
                Setup::Scanning(..) | Setup::Address | Setup::Confirm(..)
            )
        {
            self.service.cancel();
            self.busy = false;
        }
        self.message.clear();
        self.setup = Setup::Start;
        w.focus(&self.focus, cx);
        cx.notify();
    }

    fn pill(&self, label: &'static str, width: f32, primary: bool) -> gpui::Stateful<gpui::Div> {
        button(label, label)
            .rounded_full()
            .min_w(px(width))
            .px_4()
            .h(px(36.))
            .font_weight(FontWeight::SEMIBOLD)
            .when(primary, |s| {
                s.bg(rgb(BLUE))
                    .text_color(rgb(0xffffff))
                    .hover(|s| s.bg(rgb(0x1048d8)))
            })
            .when(!primary, |s| {
                s.bg(rgb(self.palette.control))
                    .hover(|s| s.bg(rgb(self.palette.border)))
            })
            .child(label)
    }

    fn link(&self, label: &'static str) -> gpui::Stateful<gpui::Div> {
        let color = if self.palette.surface == 0xffffff {
            BLUE
        } else {
            self.palette.accent
        };
        button(label, label)
            .h(px(36.))
            .text_color(rgb(color))
            .font_weight(FontWeight::MEDIUM)
            .hover(|s| s.underline())
            .child(label)
    }

    fn folder_button(
        &self,
        label: &'static str,
        cx: &mut Context<Self>,
    ) -> gpui::Stateful<gpui::Div> {
        button("choose-folder", label)
            .min_w(px(236.))
            .px_4()
            .h(px(48.))
            .rounded_full()
            .gap_2()
            .bg(rgb(BLUE))
            .text_color(rgb(0xffffff))
            .font_weight(FontWeight::SEMIBOLD)
            .hover(|s| s.bg(rgb(0x1048d8)))
            .child(icon("folder", 20., 0xffffff))
            .child(label)
            .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx)))
    }

    pub(super) fn onboarding(&self, height: f32, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let t = crate::i18n::strings();
        let settings =
            self.page == Page::Settings && matches!(self.setup, Setup::Start | Setup::Sharing);
        let dialog = matches!(
            self.setup,
            Setup::Address | Setup::Confirm(..) | Setup::Help
        );
        let mut frame = div()
            .relative()
            .size_full()
            .flex()
            .flex_col()
            .items_center()
            .justify_center();
        if !settings {
            frame = frame.child(
                div()
                    .absolute()
                    .top(px(24.))
                    .h(px(40.))
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(gpui::img("logo.svg").size(px(36.)))
                    .child(
                        div()
                            .text_size(px(20.))
                            .line_height(px(28.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child("Syncstr"),
                    ),
            );
        } else {
            frame = frame.bg(rgb(c.control));
        }
        let heading = |label: String| {
            div()
                .id("setup-heading")
                .role(Role::Label)
                .aria_label(label.clone())
                .max_w_full()
                .truncate()
                .text_size(px(28.))
                .line_height(px(36.))
                .font_weight(FontWeight::BOLD)
                .child(label)
        };
        let message = || {
            div()
                .max_w_full()
                .text_color(rgb(c.secondary))
                .child(self.message.clone())
        };
        if self.fatal {
            return frame
                .child(heading(t.library_unavailable.into()))
                .child(message())
                .into_any_element();
        }
        if dialog || settings {
            return frame
                .child(
                    div()
                        .absolute()
                        .inset_0()
                        .flex()
                        .items_center()
                        .justify_center()
                        .when(dialog, |s| s.bg(gpui::rgba(0x18182433)))
                        .child(match self.setup {
                            Setup::Help | Setup::Sharing => self.guide(cx),
                            Setup::Start => self.library_settings(cx),
                            _ => self.connection(cx),
                        }),
                )
                .into_any_element();
        }
        let column = || div().flex().flex_col().items_center().max_w_full();
        let mut main = column().px_8().gap_8();
        match &self.setup {
            Setup::Scanning(name, done, total) => {
                let fraction = if *total == 0 {
                    0.
                } else {
                    *done as f32 / *total as f32
                };
                let status = if *total == 0 {
                    t.scan_searching.into()
                } else {
                    (t.scan_progress)(*done, *total)
                };
                main = main
                    .when(height >= 600., |s| s.pb(px(64.)))
                    .child(gpui::img("sleeves.svg").w(px(308.)).h(px(153.3)))
                    .child(
                        column()
                            .gap_4()
                            .child(heading(t.scan_heading.into()))
                            .child(
                                div()
                                    .max_w_full()
                                    .flex()
                                    .items_center()
                                    .gap_2()
                                    .text_color(rgb(c.secondary))
                                    .child(icon("folder", 20., c.accent))
                                    .child(div().min_w_0().truncate().child(name.clone())),
                            ),
                    )
                    .child(
                        div()
                            .w(px(360.))
                            .flex()
                            .flex_col()
                            .gap_2()
                            .child(
                                div()
                                    .w_full()
                                    .h(px(6.))
                                    .bg(rgb(c.control))
                                    .rounded_full()
                                    .child(
                                        div()
                                            .w(relative(fraction))
                                            .h_full()
                                            .bg(rgb(BLUE))
                                            .rounded_full(),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .justify_between()
                                    .text_color(rgb(c.secondary))
                                    .id("scan-progress")
                                    .role(Role::Label)
                                    .aria_label(status.clone())
                                    .child(status)
                                    .when(*total > 0, |s| {
                                        s.child(
                                            div()
                                                .text_color(rgb(c.accent))
                                                .child(format!("{:.0}%", 100. * fraction)),
                                        )
                                    }),
                            ),
                    )
                    .child(
                        self.pill(t.cancel, 132., false)
                            .on_click(cx.listener(|this, _, w, cx| this.close_setup(w, cx))),
                    );
            }
            Setup::Empty(name) => {
                main = main
                    .child(
                        column()
                            .gap_4()
                            .child(icon("folder", 64., c.secondary))
                            .child(heading((t.scan_empty_heading)(name)))
                            .child(div().text_color(rgb(c.secondary)).child(t.scan_empty_hint)),
                    )
                    .child(
                        column()
                            .gap_2()
                            .child(self.folder_button(t.choose_another_folder, cx))
                            .child(
                                self.link(if self.library.id.is_empty() {
                                    t.back_to_start
                                } else {
                                    t.back
                                })
                                .on_click(cx.listener(|this, _, w, cx| this.close_setup(w, cx))),
                            ),
                    );
            }
            _ => {
                let scale = ((height - 385.) / 219.).clamp(0.5, 1.);
                let description = column()
                    .gap_1()
                    .text_color(rgb(c.secondary))
                    .child(t.welcome_line_1)
                    .child(t.welcome_line_2);
                main =
                    main.pt(px(48.))
                        .child(
                            div()
                                .w(px(440. * scale))
                                .h(px(204. * scale))
                                .relative()
                                .child(
                                    gpui::img("sleeves.svg")
                                        .absolute()
                                        .w_full()
                                        .h(px(219. * scale)),
                                ),
                        )
                        .child(
                            column()
                                .gap_4()
                                .child(heading(t.welcome_heading.into()))
                                .child(description),
                        )
                        .child(
                            column()
                                .gap_2()
                                .child(self.folder_button(t.choose_folder, cx))
                                .child(self.link(t.connect_other_device).on_click(
                                    cx.listener(|this, _, w, cx| this.edit_address(w, cx)),
                                )),
                        );
            }
        }
        frame
            .child(main)
            .when(!self.message.is_empty(), |s| s.child(message()))
            .into_any_element()
    }

    fn connection(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let t = crate::i18n::strings();
        let confirm = matches!(self.setup, Setup::Confirm(..));
        let mut buttons = div().w_full().flex().items_center().gap_2();
        let mut panel = div()
            .flex()
            .flex_col()
            .justify_center()
            .gap_8()
            .w(px(496.))
            .min_h(px(340.))
            .p_8()
            .bg(rgb(c.surface))
            .rounded(px(16.))
            .shadow_xl();
        let header = |title: String, subtitle: String| {
            div()
                .flex()
                .flex_col()
                .gap_2()
                .child(
                    div()
                        .text_size(px(20.))
                        .line_height(px(28.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(title),
                )
                .child(div().text_color(rgb(c.secondary)).child(subtitle))
        };
        if let Setup::Confirm(url, info) = &self.setup {
            panel = panel
                .child(header(
                    (t.confirm_title)(&info.name),
                    (t.confirm_subtitle)(&info.name),
                ))
                .child(
                    div()
                        .flex()
                        .h(px(72.))
                        .items_center()
                        .gap_4()
                        .rounded_lg()
                        .bg(rgb(c.sidebar))
                        .px_4()
                        .child(icon("layers", 28., c.accent))
                        .child(
                            div()
                                .min_w_0()
                                .flex()
                                .flex_col()
                                .gap_1()
                                .child(
                                    div()
                                        .truncate()
                                        .font_weight(FontWeight::MEDIUM)
                                        .child(info.name.clone()),
                                )
                                .child(
                                    div()
                                        .truncate()
                                        .text_color(rgb(c.secondary))
                                        .child(url.trim_start_matches("https://").to_owned()),
                                ),
                        ),
                );
            if !self.busy {
                buttons = buttons.child(
                    self.link(t.edit_address)
                        .px_2()
                        .on_click(cx.listener(|this, _, w, cx| this.edit_address(w, cx))),
                );
            }
        } else {
            panel = panel
                .child(header(t.connect_title.into(), t.connect_subtitle.into()))
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_2()
                        .child(
                            div()
                                .text_color(rgb(c.secondary))
                                .text_size(px(12.))
                                .line_height(px(16.))
                                .child(t.host_address_label),
                        )
                        .child(self.address.clone())
                        .child(
                            self.link(t.how_to_open)
                                .justify_start()
                                .h(px(28.))
                                .on_click(cx.listener(|this, _, w, cx| {
                                    if !this.busy {
                                        this.setup = Setup::Help;
                                        this.message.clear();
                                        w.focus(&this.focus, cx);
                                        cx.notify();
                                    }
                                })),
                        ),
                );
        }
        let label = match (confirm, self.busy) {
            (true, true) => t.connecting,
            (true, false) => t.connect,
            (false, true) => t.checking,
            (false, false) => t.check_library,
        };
        buttons = buttons
            .child(div().flex_1())
            .child(
                self.pill(t.cancel, 112., false)
                    .on_click(cx.listener(|this, _, w, cx| this.close_setup(w, cx))),
            )
            .child(
                self.pill(label, if confirm { 92. } else { 152. }, true)
                    .when(self.busy, |s| s.opacity(0.6))
                    .on_click(cx.listener(|this, _, _, cx| this.connect(cx))),
            );
        panel
            .when(!self.message.is_empty(), |s| {
                s.child(
                    div()
                        .text_color(rgb(c.secondary))
                        .child(self.message.clone()),
                )
            })
            .child(buttons)
            .into_any_element()
    }

    fn library_settings(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let t = crate::i18n::strings();
        let card = || {
            div()
                .bg(rgb(c.surface))
                .rounded_lg()
                .border_1()
                .border_color(rgb(c.border))
                .p_4()
        };
        let mut panel = div()
            .w(px(560.))
            .p_5()
            .flex()
            .flex_col()
            .gap_5()
            .rounded(px(16.))
            .bg(rgb(c.sidebar))
            .shadow_xl()
            .child(
                div()
                    .flex()
                    .justify_center()
                    .items_center()
                    .gap_2()
                    .font_weight(FontWeight::SEMIBOLD)
                    .child(icon("layers", 20., c.accent))
                    .child(t.sidebar_library),
            )
            .child(
                card()
                    .flex()
                    .flex_col()
                    .gap_3()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .pb_3()
                            .border_b_1()
                            .border_color(rgb(c.border))
                            .child(div().flex_none().font_weight(FontWeight::MEDIUM).child(
                                if self.local() {
                                    t.library_folder_here
                                } else {
                                    t.library_connected
                                },
                            ))
                            .child(div().flex_1())
                            .child(icon(
                                if self.local() { "folder" } else { "layers" },
                                20.,
                                c.accent,
                            ))
                            .child(
                                div()
                                    .min_w_0()
                                    .truncate()
                                    .text_color(rgb(c.secondary))
                                    .child(self.name.clone()),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .justify_between()
                            .child(t.track_total_label)
                            .child(
                                div()
                                    .text_color(rgb(c.secondary))
                                    .child((t.tracks_count)(self.library.tracks.len())),
                            ),
                    ),
            );
        if self.local() {
            panel = panel.child(
                card()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(div().font_weight(FontWeight::MEDIUM).child(t.share_title))
                            .child(div().text_color(rgb(c.secondary)).child(t.share_hint)),
                    )
                    .child(self.pill(t.show_setup, 144., false).on_click(cx.listener(
                        |this, _, _, cx| {
                            this.setup = Setup::Sharing;
                            cx.notify();
                        },
                    ))),
            );
        }
        panel
            .when(self.busy || !self.message.is_empty(), |s| {
                s.child(div().text_color(rgb(c.secondary)).child(if self.busy {
                    t.settings_busy.to_string()
                } else {
                    self.message.clone()
                }))
            })
            .child(
                div()
                    .flex()
                    .gap_4()
                    .items_center()
                    .child(
                        self.link(t.choose_folder)
                            .when(self.busy, |s| s.opacity(0.5))
                            .on_click(cx.listener(|this, _, _, cx| this.choose_folder(cx))),
                    )
                    .child(
                        self.link(t.connect_other_device)
                            .when(self.busy, |s| s.opacity(0.5))
                            .on_click(cx.listener(|this, _, w, cx| this.edit_address(w, cx))),
                    )
                    .child(div().flex_1())
                    .child(
                        self.pill(t.done, 96., true)
                            .on_click(cx.listener(|this, _, w, cx| this.close_setup(w, cx))),
                    ),
            )
            .into_any_element()
    }

    fn guide(&self, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let sharing = matches!(self.setup, Setup::Sharing);
        let t = crate::i18n::strings();
        let (title, subtitle, steps, back) = if sharing {
            (t.share_title, t.share_subtitle, t.share_steps, t.share_back)
        } else {
            (t.how_to_open, t.help_subtitle, t.help_steps, t.help_back)
        };
        let mut actions = div().flex().items_center();
        if !sharing {
            actions = actions.child(self.link(t.welcome_heading).px_2().on_click(cx.listener(
                |this, _, w, cx| {
                    this.setup = Setup::Start;
                    w.focus(&this.focus, cx);
                    if !this.library.id.is_empty() {
                        this.choose_folder(cx);
                    }
                    cx.notify();
                },
            )));
        }
        div()
            .w(px(576.))
            .min_h(px(if sharing { 484. } else { 440. }))
            .p_8()
            .flex()
            .flex_col()
            .justify_between()
            .gap_8()
            .bg(rgb(c.surface))
            .rounded(px(16.))
            .shadow_xl()
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .text_size(px(20.))
                            .line_height(px(28.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(title),
                    )
                    .child(div().text_color(rgb(c.secondary)).child(subtitle)),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_5()
                    .children(steps.into_iter().enumerate().map(|(i, (title, body))| {
                        div()
                            .flex()
                            .gap_4()
                            .child(
                                div()
                                    .size(px(32.))
                                    .flex_none()
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .rounded_full()
                                    .bg(rgb(c.control))
                                    .text_color(rgb(c.accent))
                                    .child((i + 1).to_string()),
                            )
                            .child(
                                div()
                                    .flex_1()
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .child(div().font_weight(FontWeight::MEDIUM).child(title))
                                    .child(div().text_color(rgb(c.secondary)).child(body)),
                            )
                    })),
            )
            .child(
                actions.child(div().flex_1()).child(
                    self.pill(back, 136., true)
                        .on_click(cx.listener(|this, _, w, cx| this.close_setup(w, cx))),
                ),
            )
            .into_any_element()
    }
}
