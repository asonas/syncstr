use super::*;
use crate::i18n::SaveScope;

#[derive(Clone)]
pub(super) enum Popup {
    Track(Box<Track>),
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
        let tr = crate::i18n::strings();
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
                let t = (**track).clone();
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
                for (next, label) in [(true, tr.play_next), (false, tr.add_to_queue)] {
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
                        tr.remove_favorite
                    } else {
                        tr.add_favorite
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
                    panel = panel.child(action((tr.cancel_save)(job.scope)).on_click(cx.listener(
                        move |this, _, _, cx| {
                            this.popup = Some(Popup::Cancel(job.clone()));
                            cx.notify();
                        },
                    )));
                } else if !self.local() {
                    let saved = self.saved(&t);
                    let pending = self.pending(&t);
                    let job = SaveJob::new(SaveScope::Track, std::slice::from_ref(&t));
                    if pending && !self.busy {
                        let reason = if self.cellular {
                            tr.save_waiting_wifi
                        } else {
                            self.saves
                                .failures
                                .get(&t.logical_id)
                                .map(String::as_str)
                                .unwrap_or(tr.save_resumes_online)
                        };
                        panel = panel.child(
                            div()
                                .p_2()
                                .text_color(rgb(c.secondary))
                                .child(reason.to_owned()),
                        );
                        let discard = job.clone();
                        panel = panel.child(action(tr.withdraw_save_request).on_click(
                            cx.listener(move |this, _, _, cx| {
                                this.command(Command::Discard(discard.clone()));
                                this.popup = None;
                                cx.notify();
                            }),
                        ));
                    }
                    let label = if saved {
                        tr.remove_from_device
                    } else if pending && self.cellular {
                        tr.save_now
                    } else if pending {
                        tr.retry_save
                    } else {
                        tr.save_to_device
                    };
                    if self.busy {
                        panel = panel.child(
                            div()
                                .p_2()
                                .text_color(rgb(c.secondary))
                                .child(tr.transfer_busy),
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
                        (tr.cancel_save)(job.scope),
                        (tr.cancel_save_body)(count),
                        tr.stop_saving,
                    )
                } else {
                    (
                        tr.remove_heading,
                        (tr.remove_body)(count, active),
                        tr.remove_saved,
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
                tr.close
            } else {
                tr.cancel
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
        let tr = crate::i18n::strings();
        if self.local() {
            let current = tracks
                .iter()
                .enumerate()
                .any(|(i, t)| self.is_current(t, i))
                && matches!(self.playback, Playback::Playing | Playback::Paused);
            let (label, symbol) = if current && matches!(self.playback, Playback::Playing) {
                (tr.pause, "filled-pause")
            } else {
                (tr.play, "filled-play")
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
            SaveScope::Playlist
        } else {
            SaveScope::Album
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
            ((tr.cancel_save)(scope), "activity")
        } else if remaining == 0 {
            (tr.remove_saved, "circle-check")
        } else if failed > 0 {
            (tr.retry_save, "circle-alert")
        } else {
            (tr.save_remaining, "cloud-download")
        };
        let play = tracks.clone();
        let mut controls = div()
            .flex()
            .gap_4()
            .items_center()
            .child(
                button("shuffle", tr.shuffle_play)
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
                button("play-all", tr.play)
                    .gap_2()
                    .w(px(128.))
                    .h(px(36.))
                    .bg(rgb(BLUE))
                    .text_color(rgb(0xffffff))
                    .child(icon("filled-play", 16., 0xffffff))
                    .child(tr.play)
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
            (tr.saved_of_total)(saved, total)
        } else if pending > 0 && self.cellular {
            (tr.waiting_wifi_remaining)(remaining)
        } else if failed > 0 {
            (tr.save_failed_summary)(saved, total, failed, remaining)
        } else if self.offline {
            (tr.offline_playable)(total, saved)
        } else if remaining == 0 {
            (tr.all_saved)(total)
        } else if saved > 0 || pending > 0 {
            (tr.saved_remaining)(saved, remaining)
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
