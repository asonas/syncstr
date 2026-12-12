pub enum Command {
    Play {
        key: String,

        asset: std::path::PathBuf,
        generation: u64,
    },
    Pause,
    Resume,
    Seek(f64),
    Stop,
    Shutdown,
}

pub fn start(
    events: async_channel::Sender<super::Event>,
    generation: tokio::sync::watch::Receiver<u64>,
    muted: bool,
) -> (
    std::sync::mpsc::Sender<Command>,
    std::thread::JoinHandle<()>,
) {
    let (send, receive) = std::sync::mpsc::channel();
    let join = std::thread::spawn(move || {
        let result = run(receive, events.clone(), generation, muted);
        if let Err(error) = result {
            let _ = events.try_send(super::Event::Message(format!("Windows audio: {error}")));
        }
    });
    (send, join)
}

fn run(
    receive: std::sync::mpsc::Receiver<Command>,
    events: async_channel::Sender<super::Event>,
    generation: tokio::sync::watch::Receiver<u64>,
    muted: bool,
) -> anyhow::Result<()> {
    let mut player = crate::windows_player::Player::new(muted)?;
    let mut current: Option<String> = None;
    loop {
        let next = if current.is_some() {
            receive.recv_timeout(std::time::Duration::from_millis(200))
        } else {
            receive
                .recv()
                .map_err(|_| std::sync::mpsc::RecvTimeoutError::Disconnected)
        };
        match next {
            Ok(Command::Play {
                key,

                asset,
                generation: request,
            }) => {
                if request != *generation.borrow() {
                    continue;
                }
                match player.play(asset) {
                    Ok(()) => current = Some(key),
                    Err(error) => {
                        let _ = events
                            .try_send(super::Event::Message(format!("Playback failed: {error}")));
                    }
                }
            }
            Ok(Command::Pause) => player.pause()?,
            Ok(Command::Seek(seconds)) => {
                if current.is_some()
                    && let Err(error) = player.seek(seconds)
                {
                    let _ = events.try_send(super::Event::Message(error.to_string()));
                }
            }
            Ok(Command::Resume) => player.resume()?,
            Ok(Command::Stop) => {
                player.stop()?;
                current = None;
            }
            Ok(Command::Shutdown) | Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
        }
        if let Some(key) = &current {
            if let Some(error) = player.failure() {
                let _ = events.try_send(super::Event::Playback {
                    key: key.clone(),
                    playing: false,
                    seconds: 0.,
                    duration: 0.,
                });
                player.stop()?;
                current = None;
                let _ = events.try_send(super::Event::Message(format!("Playback failed: {error}")));
                continue;
            }
            let (playing, seconds, duration) = player.state()?;
            let _ = events.try_send(super::Event::Playback {
                key: key.clone(),
                playing,
                seconds,
                duration,
            });
            if player.ended() {
                let _ = events.try_send(super::Event::Ended(key.clone()));
                player.stop()?;
                current = None;
            }
        }
    }
    player.stop()?;
    Ok(())
}
