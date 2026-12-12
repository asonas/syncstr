use super::*;

#[derive(Clone)]
pub(super) enum Popup {
    Track(Track),
    Cancel(SaveJob),
    Remove(SaveJob),
}

impl Reader {
    pub(super) fn saved(&self, t: &Track) -> bool {
        t.available && self.saves.saved.contains(&t.pin())
    }

    pub(super) fn pending(&self, t: &Track) -> bool {
        self.saves.pending.contains(&t.pin())
    }

    pub(super) fn saving_track(&self, t: &Track) -> bool {
        self.saving
            .as_ref()
            .is_some_and(|job| job.pins.contains(&t.pin()))
    }

    pub(super) fn cancel_transfer(&mut self) {
        if let Some(job) = &self.saving {
            self.popup = Some(Popup::Cancel(job.clone()));
        } else if matches!(self.playback, Playback::Preparing) {
            self.stop();
        } else {
            self.service.cancel();
            self.busy = false;
        }
    }

    pub(super) fn popup(&self, popup: &Popup, cx: &mut Context<Self>) -> AnyElement {
        let c = self.palette;
        let mut panel = div()
            .id("actions")
            .w(px(344.))
            .max_w_full()
            .max_h_full()
            .overflow_y_scroll()
            .occlude()
            .rounded_lg()
            .bg(rgb(c.surface))
            .border_1()
            .border_color(rgb(c.border))
            .p_4()
            .shadow_md();
        let action = |label: &'static str| {
            button(label, label)
                .w_full()
                .px_2()
                .h(px(36.))
                .justify_start()
                .hover(|s| s.bg(rgb(c.control)))
                .child(label)
        };
        match popup {
            Popup::Track(track) => {
                let t = track.clone();
                panel = panel
                    .child(
                        div()
                            .px_2()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(t.title.clone()),
                    )
                    .child(
                        div()
                            .px_2()
                            .mb_2()
                            .text_color(rgb(c.secondary))
                            .child(t.artist.clone()),
                    );
                for (next, label) in [(true, "次に再生"), (false, "キューに追加")] {
                    let track = t.clone();
                    panel =
                        panel.child(action(label).on_click(cx.listener(move |this, _, _, cx| {
                            if this.queue.tracks.is_empty() {
                                this.start(vec![track.clone()].into(), 0, false);
                            } else {
                                this.queue.insert(track.clone(), next);
                                if this.page == Page::Now {
                                    this.rebuild_in_place();
                                }
                            }
                            this.popup = None;
                            cx.notify();
                        })));
                }
                let id = t.logical_id.clone();
                let favorite = self.listening.favorites.contains(&id);
                panel = panel.child(
                    action(if favorite {
                        "お気に入りから外す"
                    } else {
                        "お気に入りに追加"
                    })
                    .on_click(cx.listener(move |this, _, _, cx| {
                        if !this.listening.favorites.remove(&id) {
                            this.listening.favorites.insert(id.clone());
                        }
                        this.persist_listening();
                        if this.page == Page::Favorites {
                            this.rebuild_in_place();
                        }
                        this.popup = None;
                        cx.notify();
                    })),
                );
                if self.saving_track(&t) {
                    let job = self.saving.as_ref().unwrap().clone();
                    panel = panel.child(action(cancel_label(job.scope)).on_click(cx.listener(
                        move |this, _, _, cx| {
                            this.popup = Some(Popup::Cancel(job.clone()));
                            cx.notify();
                        },
                    )));
                } else if !self.local() {
                    let saved = self.saved(&t);
                    let pending = self.pending(&t);
                    let job = SaveJob::new("曲", std::slice::from_ref(&t));
                    if pending && !self.busy {
                        let reason = if self.cellular {
                            "Wi-Fi接続待ちです。今すぐ保存するとモバイル通信を使います。"
                        } else {
                            self.saves
                                .failures
                                .get(&t.logical_id)
                                .map(String::as_str)
                                .unwrap_or("接続後に保存を再開できます。")
                        };
                        panel = panel.child(
                            div()
                                .p_2()
                                .text_color(rgb(c.secondary))
                                .child(reason.to_owned()),
                        );
                        let discard = job.clone();
                        panel = panel.child(action("保存のリクエストを取り消す").on_click(
                            cx.listener(move |this, _, _, cx| {
                                this.command(Command::Discard(discard.clone()));
                                this.popup = None;
                                cx.notify();
                            }),
                        ));
                    }
                    let label = if saved {
                        "この端末から保存を解除…"
                    } else if pending && self.cellular {
                        "今すぐ保存"
                    } else if pending {
                        "保存を再試行"
                    } else {
                        "この端末に保存"
                    };
                    if self.busy {
                        panel = panel.child(
                            div()
                                .p_2()
                                .text_color(rgb(c.secondary))
                                .child("転送の完了後に保存を変更できます"),
                        );
                    } else {
                        panel = panel.child(action(label).on_click(cx.listener(
                            move |this, _, _, cx| {
                                if saved {
                                    this.popup = Some(Popup::Remove(job.clone()));
                                } else {
                                    this.command(Command::Save(job.clone()));
                                    this.popup = None;
                                }
                                cx.notify();
                            },
                        )));
                    }
                }
            }
            Popup::Cancel(job) | Popup::Remove(job) => {
                let cancel = matches!(popup, Popup::Cancel(_));
                let count = job
                    .pins
                    .iter()
                    .filter(|p| self.saves.saved.contains(*p))
                    .count();
                let active = self
                    .queue
                    .tracks
                    .get(self.queue.current)
                    .is_some_and(|t| self.saved(t) && job.pins.contains(&t.pin()))
                    && !matches!(self.playback, Playback::Stopped | Playback::Failed(_));
                let (heading, body, confirm) = if cancel {
                    (
                        cancel_label(job.scope),
                        format!("保存が完了した{count}曲はこの端末に残ります。"),
                        "保存を中止",
                    )
                } else {
                    (
                        "この端末から保存を解除しますか？",
                        format!(
                            "{count}曲のコピーを削除します。ホストの曲は残ります。{}",
                            if active {
                                "再生中の曲は停止します。"
                            } else {
                                ""
                            }
                        ),
                        "保存を解除",
                    )
                };
                panel = panel
                    .child(div().font_weight(FontWeight::SEMIBOLD).child(heading))
                    .child(div().py_4().text_color(rgb(c.secondary)).child(body));
                let job = job.clone();
                panel = panel.child(action(confirm).text_color(rgb(c.accent)).on_click(
                    cx.listener(move |this, _, _, cx| {
                        if cancel {
                            if this.saving.as_ref().is_some_and(|j| j.pins == job.pins) {
                                this.service.cancel();
                                this.saving = None;
                                this.transfer = None;
                                this.busy = false;
                            }
                            this.command(Command::Discard(job.clone()));
                        } else {
                            if this
                                .queue
                                .tracks
                                .get(this.queue.current)
                                .is_some_and(|t| this.saved(t) && job.pins.contains(&t.pin()))
                            {
                                this.stop();
                            }
                            this.service.send(Command::Remove(job.clone()));
                        }
                        this.popup = None;
                        cx.notify();
                    }),
                ));
            }
        }
        panel = panel.child(
            action(if matches!(popup, Popup::Track(_)) {
                "閉じる"
            } else {
                "キャンセル"
            })
            .text_color(rgb(c.secondary))
            .on_click(cx.listener(|this, _, _, cx| {
                this.popup = None;
                cx.notify()
            })),
        );
        div()
            .id("action-layer")
            .absolute()
            .inset_0()
            .occlude()
            .flex()
            .items_center()
            .justify_center()
            .bg(gpui::rgba(0x00000044))
            .p_4()
            .child(panel.on_mouse_down_out(cx.listener(|this, _, _, cx| {
                this.popup = None;
                cx.notify()
            })))
            .into_any_element()
    }
    pub(super) fn album_controls(
        &self,
        tracks: Arc<[Track]>,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let c = self.palette;
        if self.local() {
            let current = tracks
                .iter()
                .enumerate()
                .any(|(i, t)| self.is_current(t, i))
                && matches!(self.playback, Playback::Playing | Playback::Paused);
            let (label, symbol) = if current && matches!(self.playback, Playback::Playing) {
                ("一時停止", "filled-pause")
            } else {
                ("再生", "filled-play")
            };
            return button("play-all", label)
                .gap_2()
                .w(px(128.))
                .h(px(36.))
                .bg(rgb(BLUE))
                .text_color(rgb(0xffffff))
                .child(icon(symbol, 16., 0xffffff))
                .child(label)
                .on_click(cx.listener(move |this, _, _, cx| {
                    if current {
                        this.toggle();
                    } else {
                        this.start(tracks.clone(), 0, false);
                    }
                    cx.notify();
                }))
                .into_any_element();
        }
        let scope = if matches!(self.page, Page::Playlist(_)) {
            "プレイリスト"
        } else {
            "アルバム"
        };
        let job = SaveJob::new(scope, &tracks);
        let total = job.pins.len();
        let saved = job
            .pins
            .iter()
            .filter(|p| self.saves.saved.contains(*p))
            .count();
        let pending = job
            .pins
            .iter()
            .filter(|p| self.saves.pending.contains(*p))
            .count();
        let failed = job
            .pins
            .iter()
            .filter(|p| self.saves.pending.contains(*p) && self.saves.failures.contains_key(&p.0))
            .count();
        let remaining = total - saved;
        let running = self
            .saving
            .as_ref()
            .filter(|s| s.scope == scope && s.pins == job.pins);
        let (label, symbol) = if running.is_some() {
            (cancel_label(scope), "activity")
        } else if remaining == 0 {
            ("保存を解除", "circle-check")
        } else if failed > 0 {
            ("保存を再試行", "circle-alert")
        } else {
            ("残りの曲を保存", "cloud-download")
        };
        let play = tracks.clone();
        let mut controls = div()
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
                        this.start(tracks.clone(), 0, true);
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
                        this.start(play.clone(), 0, false);
                        cx.notify()
                    })),
            );
        let saving = running.is_some();
        let disabled = self.busy && !saving;
        controls = controls.child(
            button("album-save", label)
                .size(px(36.))
                .rounded_full()
                .hover(|s| s.bg(rgb(c.control)))
                .when(disabled, |s| s.opacity(0.5))
                .child(icon(
                    symbol,
                    20.,
                    if saved > 0 || saving {
                        c.accent
                    } else {
                        c.text
                    },
                ))
                .on_click(cx.listener(move |this, _, _, cx| {
                    if disabled {
                        return;
                    }
                    if saving {
                        this.popup = Some(Popup::Cancel(job.clone()));
                    } else if remaining == 0 {
                        this.popup = Some(Popup::Remove(job.clone()));
                    } else {
                        this.command(Command::Save(job.clone()));
                    }
                    cx.notify();
                })),
        );
        let mut group = div()
            .flex()
            .flex_col()
            .gap_2()
            .when(self.width < 640., |s| s.items_center())
            .child(controls);
        let status = if saving {
            format!("{saved} / {total}曲を保存済み")
        } else if pending > 0 && self.cellular {
            format!("Wi-Fi接続待ち · 残り{remaining}曲")
        } else if failed > 0 {
            format!(
                "{saved} / {total}曲を保存済み · {failed}曲の保存に失敗 · 残り{remaining}曲を再試行"
            )
        } else if self.offline {
            format!("オフラインで{total}曲中{saved}曲を再生できます")
        } else if remaining == 0 {
            format!("{total}曲すべて保存済み")
        } else if saved > 0 || pending > 0 {
            format!("{saved}曲を保存済み · 残り{remaining}曲を保存")
        } else {
            String::new()
        };
        if !status.is_empty() {
            group = group.child(div().text_xs().text_color(rgb(c.secondary)).child(status));
        }
        if saving {
            group = group.child(
                div().h(px(4.)).rounded_full().bg(rgb(c.control)).child(
                    div()
                        .h_full()
                        .rounded_full()
                        .bg(rgb(c.accent))
                        .w(relative(saved as f32 / total as f32)),
                ),
            );
        }
        group.into_any_element()
    }
}

pub(super) fn cancel_label(scope: &str) -> &'static str {
    match scope {
        "アルバム" => "アルバム全体の保存を中止",
        "プレイリスト" => "プレイリスト全体の保存を中止",
        "曲" => "この曲の保存を中止",
        _ => "未完了の曲の保存を中止",
    }
}
