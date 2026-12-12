use super::*;

#[derive(Default)]
pub(super) struct Queue {
    pub tracks: Arc<[Track]>,
    pub current: usize,
    original: Option<Vec<usize>>,
}

impl Queue {
    pub fn new(tracks: Arc<[Track]>, current: usize, shuffle: bool) -> Self {
        let mut queue = Self {
            tracks,
            current,
            original: None,
        };
        if shuffle {
            queue.shuffle(false);
        }
        queue
    }

    pub fn shuffled(&self) -> bool {
        self.original.is_some()
    }

    // Positions, not track IDs, identify occurrences of the same song.
    pub fn shuffle(&mut self, keep_current: bool) {
        let mut indices: Vec<_> = (0..self.tracks.len()).collect();
        if let Some(order) = self.original.take() {
            indices.sort_unstable_by_key(|&i| order[i]);
            self.current = order[self.current];
        } else {
            if keep_current {
                fastrand::shuffle(&mut indices[self.current + 1..]);
            } else {
                fastrand::shuffle(&mut indices);
                self.current = 0;
            }
            self.original = Some(indices.clone());
        }
        self.tracks = indices
            .into_iter()
            .map(|i| self.tracks[i].clone())
            .collect();
    }

    pub fn insert(&mut self, track: Track, next: bool) {
        let mut tracks = self.tracks.to_vec();
        let at = if next && !tracks.is_empty() {
            self.current + 1
        } else {
            tracks.len()
        };
        if let Some(order) = &mut self.original {
            let position = if next {
                order[self.current] + 1
            } else {
                order.len()
            };
            for i in order.iter_mut() {
                if *i >= position {
                    *i += 1;
                }
            }
            order.insert(at, position);
        }
        tracks.insert(at, track);
        self.tracks = tracks.into();
    }

    pub fn edit(&mut self, from: usize, to: Option<usize>) {
        if from >= self.tracks.len()
            || to.is_some_and(|i| i >= self.tracks.len() || i == from)
            || (to.is_none() && from == self.current)
        {
            return;
        }
        let mut tracks = self.tracks.to_vec();
        let track = tracks.remove(from);
        if let Some(to) = to {
            tracks.insert(to, track);
            if let Some(order) = &mut self.original {
                let position = order.remove(from);
                order.insert(to, position);
            }
            if from == self.current {
                self.current = to;
            } else if from < self.current && self.current <= to {
                self.current -= 1;
            } else if to <= self.current && self.current < from {
                self.current += 1;
            }
        } else {
            if let Some(order) = &mut self.original {
                let old = order.remove(from);
                for i in order {
                    if *i > old {
                        *i -= 1;
                    }
                }
            }
            if from < self.current {
                self.current -= 1;
            }
        }
        self.tracks = tracks.into();
    }
}

#[derive(Clone)]
pub(super) struct DragTrack(pub usize, pub String);
impl Render for DragTrack {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div()
            .bg(rgb(BLUE))
            .text_color(rgb(0xffffff))
            .rounded_md()
            .px_4()
            .py_2()
            .max_w(px(320.))
            .truncate()
            .child(self.1.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn queue_edits_keep_the_playing_occurrence() {
        let t = crate::model::fixture_tracks(5);
        let mut q = Queue::new(t[..3].to_vec().into(), 1, false);
        q.insert(t[3].clone(), false);
        q.insert(t[1].clone(), true);
        assert_eq!(
            q.tracks.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
            [
                "fixture-0",
                "fixture-1",
                "fixture-1",
                "fixture-2",
                "fixture-3"
            ]
        );
        q.edit(0, Some(3));
        assert_eq!(q.current, 0);
        q.edit(1, None);
        assert_eq!(q.tracks[q.current], t[1]);
        q.shuffle(true);
        q.insert(t[4].clone(), true);
        q.shuffle(true);
        assert_eq!(
            &*q.tracks,
            &[
                t[1].clone(),
                t[4].clone(),
                t[2].clone(),
                t[0].clone(),
                t[3].clone()
            ]
        );
    }
}
