//! Check native playback without using a personal profile or library.
#[cfg(windows)]
#[path = "../src/windows_player.rs"]
mod windows_player;

#[cfg(not(windows))]
fn main() {
    eprintln!("Windows-only verification example");
}

#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    let root = tempfile::tempdir_in(std::env::current_dir()?)?;
    let mut wav = Vec::new();
    let sample_rate = 8000u32;
    let length = sample_rate * 2;
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + length).to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&sample_rate.to_le_bytes());
    wav.extend_from_slice(&(sample_rate * 2).to_le_bytes());
    wav.extend_from_slice(&2u16.to_le_bytes());
    wav.extend_from_slice(&16u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&length.to_le_bytes());
    for sample in 0..sample_rate {
        let value = ((f64::from(sample) * 440.0 * std::f64::consts::TAU / f64::from(sample_rate))
            .sin()
            * 2000.0) as i16;
        wav.extend_from_slice(&value.to_le_bytes());
    }
    // Reproduce the nested library and audio hashes of a real desktop profile.
    let folder = root
        .path()
        .join("profile/host-v1")
        .join("a".repeat(64))
        .join("audio");
    std::fs::create_dir_all(&folder)?;
    let path = folder.join(format!("{}.wav", "b".repeat(64)));
    std::fs::write(&path, wav)?;
    let muted = !std::env::args().any(|arg| arg == "--audible");
    let mut player = windows_player::Player::new(muted)?;
    player.volume(0.5)?;
    player.play(path.clone(), false)?;
    // Simulate removing the last save while MediaPlayer still holds its source.
    std::fs::remove_file(path)?;
    let start = std::time::Instant::now();
    loop {
        let (playing, seconds, duration) = player.state()?;
        if let Some(error) = player.failure() {
            anyhow::bail!("MediaPlayer reported an error: {error}");
        }
        let _ = player.ended();
        if playing && seconds > 0.2 && duration > 0.9 {
            player.pause()?;
            let paused = player.state()?.1;
            std::thread::sleep(std::time::Duration::from_millis(100));
            anyhow::ensure!(
                (player.state()?.1 - paused).abs() < 0.05,
                "pause did not stop the clock"
            );
            player.seek(0.5)?;
            player.resume()?;
            std::thread::sleep(std::time::Duration::from_millis(200));
            anyhow::ensure!(player.state()?.1 > 0.5, "resume did not advance playback");
            player.stop()?;
            println!(
                "PASS: Windows MediaPlayer decoded 1 s WAV, advanced position, paused/resumed/stopped (muted={muted})"
            );
            return Ok(());
        }
        anyhow::ensure!(
            start.elapsed() < std::time::Duration::from_secs(15),
            "Windows MediaPlayer did not start: playing={playing}, seconds={seconds}, duration={duration}"
        );
        std::thread::sleep(std::time::Duration::from_millis(25));
    }
}
