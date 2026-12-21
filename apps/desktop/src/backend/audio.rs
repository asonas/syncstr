pub enum Command {
    Play {
        asset: std::path::PathBuf,
        generation: u64,
        local: bool,
    },
    Volume(f64),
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
            let _ = events.try_send(super::Event::Message((crate::i18n::strings()
                .audio_engine_error)(
                &error.to_string()
            )));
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
    player.volume(1.)?;
    let mut current: Option<u64> = None;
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
                asset,
                generation: request,
                local,
            }) => {
                if request != *generation.borrow() {
                    continue;
                }
                match player.play(asset, local) {
                    Ok(()) => current = Some(request),
                    Err(error) => {
                        let _ = events.try_send(super::Event::Failed(
                            request,
                            (crate::i18n::strings().audio_open_failed)(&error.to_string()),
                        ));
                    }
                }
            }
            Ok(Command::Volume(v)) => player.volume(v)?,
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
        if let Some(key) = current {
            if let Some(error) = player.failure() {
                player.stop()?;
                current = None;
                let _ = events.try_send(super::Event::Failed(
                    key,
                    (crate::i18n::strings().audio_play_failed)(&error.to_string()),
                ));
                continue;
            }
            let (playing, seconds, duration) = player.state()?;
            let _ = events.try_send(super::Event::Playback {
                key,
                playing,
                seconds,
                duration,
            });
            if player.ended() {
                let _ = events.try_send(super::Event::Ended(key));
                player.stop()?;
                current = None;
            }
        }
    }
    player.stop()?;
    Ok(())
}
