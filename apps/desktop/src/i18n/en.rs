use super::{SaveScope, Strings};

const MONTHS: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

fn tracks(count: usize) -> String {
    if count == 1 {
        "1 track".into()
    } else {
        format!("{count} tracks")
    }
}

fn cancel_save(scope: SaveScope) -> &'static str {
    match scope {
        SaveScope::Album => "Stop saving the whole album",
        SaveScope::Playlist => "Stop saving the whole playlist",
        SaveScope::Track => "Stop saving this track",
        SaveScope::Pending => "Stop saving unfinished tracks",
    }
}

fn saving_status(scope: SaveScope, count: usize, total: usize) -> String {
    let head = match scope {
        SaveScope::Album => "Saving album",
        SaveScope::Playlist => "Saving playlist",
        SaveScope::Track => "Saving track",
        SaveScope::Pending => "Saving unfinished tracks",
    };
    format!("{head}  ·  {count} of {total} tracks")
}

fn cancel_save_body(count: usize) -> String {
    match count {
        0 => "No tracks had finished saving.".into(),
        1 => "The track that finished saving stays on this device.".into(),
        _ => format!("The {count} tracks that finished saving stay on this device."),
    }
}

fn remove_body(count: usize, playing: bool) -> String {
    let copies = if count == 1 {
        "1 saved copy".to_owned()
    } else {
        format!("{count} saved copies")
    };
    let stop = if playing {
        " The playing track will stop."
    } else {
        ""
    };
    format!("This deletes {copies} from this device. Tracks on the host are not affected.{stop}")
}

fn all_saved(total: usize) -> String {
    if total == 1 {
        "1 track saved".into()
    } else {
        format!("All {total} tracks saved")
    }
}

pub(crate) const STRINGS: Strings = Strings {
    app_title: "Syncstr Desktop",

    play: "Play",
    pause: "Pause",
    cancel: "Cancel",
    close: "Close",
    back: "Back",
    done: "Done",
    loading: "Loading…",
    shuffle: "Shuffle",
    retry: "Try again",
    no_results: "No results",

    demo_heading: "Tracks (demo)",
    tracks_label: "Tracks",
    no_matching_tracks: "No matching tracks",
    demo_now_playing: |title, artist| format!("Now playing: {title} — {artist}"),
    demo_paused: |title, artist| format!("Paused: {title} — {artist}"),
    demo_idle: "No track playing",

    search_tracks: "Search tracks",
    search_library: "Search library",
    search_artists: "Search artists",
    search_albums: "Search albums",
    search_queue: "Search queue",
    host_address_label: "Host address",

    state_stopped: "Stopped",
    state_preparing: "Preparing",
    state_playing: "Playing",
    state_paused: "Paused",
    state_failed: "Can't play",

    open_folder_prompt: "Open",
    folder_pick_failed: |error| format!("Couldn't choose the folder. {error}"),
    enter_host_address: "Enter a host name or an HTTPS address.",
    library_unavailable: "Can't open the library",
    scan_searching: "Looking for music files…",
    scan_progress: |done, total| format!("{done} of {total} tracks"),
    scan_heading: "Loading your music",
    scan_empty_heading: |name| format!("No tracks found in “{name}”"),
    scan_empty_hint: "Choose a folder that contains music files.",
    choose_another_folder: "Choose another folder…",
    back_to_start: "Back to start",

    welcome_heading: "Listen to music on this PC",
    welcome_line_1: "Choose a music folder and your songs are arranged by album and artist.",
    welcome_line_2: "Your original files are never moved or copied.",
    choose_folder: "Choose folder…",
    connect_other_device: "Connect to a library on another device…",

    confirm_title: |name| format!("Connect to “{name}”?"),
    confirm_subtitle: |name| {
        format!("Once connected, you can listen to music from “{name}” on this PC.")
    },
    edit_address: "Edit address",
    connect_title: "Connect to a library",
    connect_subtitle: "Enter the address of the device that manages your music.",
    how_to_open: "How to open a library on another device",
    connecting: "Connecting…",
    connect: "Connect",
    checking: "Checking…",
    check_library: "Check library",

    library_folder_here: "Music folder on this PC",
    library_connected: "Connected library",
    track_total_label: "Tracks",
    share_title: "Listen on other devices",
    share_hint: "Songs on this PC aren't shared automatically.",
    show_setup: "See how to set up…",
    settings_busy: "You can change the library after the current task finishes.",

    share_subtitle: "To share your songs, you need a device that serves your music (the host).",
    share_steps: [
        (
            "Set up a host",
            "Set up Syncstr Headless on a Mac or NAS and add the songs you want to hear. Keep the host turned on while you listen.",
        ),
        (
            "Connect your devices with Tailscale",
            "Connect both devices to the same Tailscale network. Set up Tailscale Serve on the host and note its HTTPS address.",
        ),
        (
            "Open Syncstr on the device you listen on",
            "Choose “Connect to a library on another device”, enter the address, check the library name and connect.",
        ),
    ],
    share_back: "Back to settings",
    help_subtitle: "Follow these steps if another device is already sharing music.",
    help_steps: [
        (
            "Find the host address",
            "Ask the administrator of the device that shares the music (the host) for the Syncstr connection address.",
        ),
        (
            "Make sure this PC can reach the host",
            "If you use Tailscale, turn it on for this PC too.",
        ),
        (
            "Open the library",
            "Enter the address and choose “Check library”. If the library name is right, choose “Connect”.",
        ),
    ],
    help_back: "Back to address",

    play_next: "Play next",
    add_to_queue: "Add to queue",
    add_favorite: "Add to favorites",
    remove_favorite: "Remove from favorites",
    cancel_save,
    saving_status,
    save_waiting_wifi: "Waiting for Wi-Fi. Saving now uses mobile data.",
    save_resumes_online: "You can resume saving after you connect.",
    withdraw_save_request: "Withdraw save request",
    remove_from_device: "Remove saved copy from this device…",
    save_now: "Save now",
    retry_save: "Retry saving",
    save_to_device: "Save to this device",
    transfer_busy: "You can change saves after the transfer finishes.",
    cancel_save_body,
    remove_heading: "Remove the saved copy from this device?",
    remove_body,
    stop_saving: "Stop saving",
    remove_saved: "Remove saved copies",
    shuffle_play: "Shuffle play",
    save_remaining: "Save remaining tracks",
    saved_of_total: |saved, total| format!("{saved} of {total} tracks saved"),
    waiting_wifi_remaining: |remaining| format!("Waiting for Wi-Fi · {remaining} left"),
    save_failed_summary: |saved, total, failed, remaining| {
        format!("{saved} of {total} saved · {failed} failed · retrying {remaining}")
    },
    offline_playable: |total, saved| format!("{saved} of {total} tracks available offline"),
    all_saved,
    saved_remaining: |saved, remaining| format!("{saved} saved · {remaining} left to save"),
    grid_saved_all: all_saved,
    grid_saved_partial: |saved, total| format!("{saved} of {total} tracks saved"),

    play_all: "Play all",
    sort_year_order: "Change release year order",
    newest_first: "Newest first",
    oldest_first: "Oldest first",
    recently_added: "Recently added",
    see_all_recent: "See all recently added items",
    see_all: "See all",
    no_lyrics: "No lyrics for this song",
    date_added_unknown: "Date added unknown",
    month_year: |year, month| {
        let name = MONTHS
            .get((month as usize).wrapping_sub(1))
            .copied()
            .unwrap_or_default();
        format!("{name} {year}")
    },
    year_label: |year| year.to_string(),
    year_unknown: "Release year unknown",
    tracks_count: tracks,
    tracks_and_minutes: |count, minutes| format!("{} / {minutes} min", tracks(count)),
    minutes: |minutes| format!("{minutes} min"),
    minutes_seconds: |minutes, seconds| format!("{minutes} min {seconds} sec"),
    playlist_conflicted: "This playlist has a conflict",
    open_album_of: |title| format!("Open the album containing {title}"),
    column_title: "Title",
    column_artist: "Artist",
    column_album: "Album",
    column_time: "Time",
    track_unavailable: "Unavailable",
    track_saved: "Saved",
    track_saving: "Saving",
    track_waiting_wifi: "Waiting for Wi-Fi",
    track_save_failed: "Save failed",
    track_save_pending: "Waiting to save",
    needs_connection: "Connection required",
    track_menu: |title, status| format!("More options for {title} {status}"),
    remove_from_queue: "Remove from queue",
    remove: "Remove",

    sidebar_library: "Library",
    favorites: "Favorites",
    saved_on_device: "Saved on this device",
    recently_played: "Recently played",
    albums: "Albums",
    artists: "Artists",
    songs: "Songs",
    hidden_albums: "Hidden albums",
    this_pc: "This PC",
    library_settings: "Library settings",
    playlists: "Playlists",
    refresh_library: "Refresh library",
    settings: "Settings",
    sort: "Sort",
    sort_by: "Sort by",
    sort_order: "Order",
    ascending: "Ascending",
    descending: "Descending",

    choose_artist: "Select an artist",
    no_results_hint: "No results. Try a different search term.",
    add_music_to_host: "Add music to the host, then refresh the library.",
    no_albums: "No albums to show",
    favorites_empty: "Add songs to favorites from the song menu",
    saved_empty: "Albums and songs you save appear here",
    history_empty: "Songs you play appear here",
    nothing_here: "Nothing to show",

    nothing_to_play: "No tracks can be played. Check your connection to the host.",
    no_saved_to_play: "No saved tracks can be played",
    not_saved_hint: "This track isn't saved. Connect to the host and refresh the library.",
    previous_track: "Previous track",
    next_track: "Next track",
    cancel_preparing: "Stop preparing playback",
    repeat_off: "Repeat off",
    repeat_all: "Repeat all",
    repeat_one: "Repeat one",
    volume_down: "Volume down",
    volume_up: "Volume up",
    choose_output: "Choose Windows audio output",
    output: "Output",
    lyrics: "Lyrics",
    playback_queue: "Playback queue",
    queue: "Queue",
    choose_saved_track: "Choose a saved track",
    fetching_audio: "Getting audio…  Stop",
    mini_failed: "Can't play · Details",
    mini_preparing: "Preparing…",

    previous_library_shown: "Showing the last library you used",
    listening_save_failed: |error| format!("Couldn't save favorites and history. {error}"),
    host_timeout: "The host didn't respond in time.",
    host_unreachable: "Can't reach the host. Check your network and Tailscale.",
    save_failures: |count| {
        format!(
            "{} couldn't be saved. Open a track's menu to see why.",
            tracks(count)
        )
    },
    audio_not_found: "Audio file not found. Refresh the library.",
    connect_to_host: "Connect to the host first.",
    audio_unavailable: "This audio isn't available.",
    profile_in_use: "This profile is already open.",
    folder_open_failed: |label, error| format!("Can't open “{label}”. {error}"),
    unknown_artist: "Unknown artist",
    unknown_album: "Unknown album",
    artist_separator: ", ",
    saved_copy_unverified: "Couldn't verify the saved audio on this device. Connect to the host and save it again.",
    audio_open_failed: |error| format!("Couldn't open the audio. {error}"),
    audio_play_failed: |error| format!("Couldn't play the audio. {error}"),
    audio_engine_error: |error| format!("Windows audio: {error}"),
    invalid_origin: "Enter an HTTPS host address without a path, credentials or query.",
    host_http: |status| format!("The host returned HTTP {status}."),
    host_response_too_large: "The host's response is too large.",
    library_info_missing: "The host didn't provide library information.",
    unexpected_catalog_response: "The host sent an unexpected response to the library update.",
    host_library_changed: "The host's library has changed. Check the host again.",
    catalog_mismatch: "The library data from the host doesn't match its identifier.",
    audio_http: |status| format!("The audio request returned HTTP {status}."),
    audio_size_mismatch: "The audio file size doesn't match.",
    audio_too_large: "The audio file is larger than expected.",
    audio_verification_failed: "Couldn't verify the audio file.",
    invalid_artwork_id: "The artwork ID isn't valid.",
    artwork_verification_failed: "Couldn't verify the artwork.",
    catalog_alias_cycle: "The host's library data contains a circular reference.",
    catalog_identity_missing: "The host's library data has no identifier.",
    catalog_invalid_track: "The host's library contains an invalid track.",
    stored_address_invalid: "The saved host address isn't valid.",
    version_unavailable: "This version of the audio isn't available.",
};
