//! UI localization.
//!
//! English is the source and fallback language; Japanese is the second one.
//! The language is chosen once at startup from the OS and cannot be changed in
//! the app. Every user-visible message is a field of [`Strings`], and each
//! language defines one `STRINGS` table, so a missing translation fails to
//! compile. To add a language, add a [`Locale`] variant, a table module and
//! one arm in [`strings_for`].
//!
//! Set `SYNCSTR_LANG=en` or `SYNCSTR_LANG=ja` to override the OS language.

// Windows-only messages are unused on other platforms.
#![cfg_attr(not(windows), allow(dead_code))]

mod en;
mod ja;

use std::sync::OnceLock;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Locale {
    En,
    Ja,
}

impl Locale {
    /// Maps a BCP 47 or POSIX locale tag (`ja-JP`, `ja_JP.UTF-8`) to a
    /// supported language. Anything that is not Japanese is English.
    #[cfg(any(not(windows), test))]
    pub fn from_tag(tag: &str) -> Self {
        let primary = tag
            .trim()
            .split(['-', '_', '.', '@'])
            .next()
            .unwrap_or_default();
        if primary.eq_ignore_ascii_case("ja") {
            Self::Ja
        } else {
            Self::En
        }
    }

    /// Parses the value of `SYNCSTR_LANG`. Unsupported values are ignored.
    pub fn from_override(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "en" => Some(Self::En),
            "ja" => Some(Self::Ja),
            _ => None,
        }
    }

    /// Maps a Windows language identifier (LANGID) to a supported language.
    #[cfg(any(windows, test))]
    pub fn from_langid(langid: u16) -> Self {
        const LANG_JAPANESE: u16 = 0x11;
        if langid & 0x3ff == LANG_JAPANESE {
            Self::Ja
        } else {
            Self::En
        }
    }

    /// Picks the first non-empty value, in order, as the POSIX locale
    /// (`LC_ALL`, `LC_MESSAGES`, `LANG`).
    #[cfg(any(not(windows), test))]
    pub fn from_posix(values: &[Option<String>]) -> Self {
        values
            .iter()
            .flatten()
            .find(|value| !value.trim().is_empty())
            .map_or(Self::En, |value| Self::from_tag(value))
    }
}

fn detect() -> Locale {
    if let Ok(value) = std::env::var("SYNCSTR_LANG")
        && let Some(locale) = Locale::from_override(&value)
    {
        return locale;
    }
    system_locale()
}

#[cfg(windows)]
fn system_locale() -> Locale {
    // The user's display language, which is the first preferred UI language.
    // SAFETY: The call takes no arguments and has no preconditions.
    let langid = unsafe { windows::Win32::Globalization::GetUserDefaultUILanguage() };
    Locale::from_langid(langid)
}

#[cfg(not(windows))]
fn system_locale() -> Locale {
    let values: Vec<_> = ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .map(|key| std::env::var(key).ok())
        .collect();
    Locale::from_posix(&values)
}

static LOCALE: OnceLock<Locale> = OnceLock::new();

/// The language chosen at startup.
pub fn locale() -> Locale {
    *LOCALE.get_or_init(detect)
}

/// Chooses the language now. Calling it is optional; the first lookup does it.
pub fn init() {
    locale();
}

pub fn strings_for(locale: Locale) -> &'static Strings {
    match locale {
        Locale::En => &en::STRINGS,
        Locale::Ja => &ja::STRINGS,
    }
}

pub fn strings() -> &'static Strings {
    strings_for(locale())
}

/// What a save request covers. It identifies a transfer and selects its wording.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SaveScope {
    Track,
    Album,
    Playlist,
    /// Tracks left over from earlier requests.
    Pending,
}

pub struct Strings {
    pub app_title: &'static str,

    // Shared controls and states
    pub play: &'static str,
    pub pause: &'static str,
    pub cancel: &'static str,
    pub close: &'static str,
    pub back: &'static str,
    pub done: &'static str,
    pub loading: &'static str,
    pub shuffle: &'static str,
    pub retry: &'static str,
    pub no_results: &'static str,

    // Demo window
    pub demo_heading: &'static str,
    pub tracks_label: &'static str,
    pub no_matching_tracks: &'static str,
    pub demo_now_playing: fn(&str, &str) -> String,
    pub demo_paused: fn(&str, &str) -> String,
    pub demo_idle: &'static str,

    // Fields
    pub search_tracks: &'static str,
    pub search_library: &'static str,
    pub search_artists: &'static str,
    pub search_albums: &'static str,
    pub search_queue: &'static str,
    pub host_address_label: &'static str,

    // Playback state labels (accessibility)
    pub state_stopped: &'static str,
    pub state_preparing: &'static str,
    pub state_playing: &'static str,
    pub state_paused: &'static str,
    pub state_failed: &'static str,

    // Setup: folder and scanning
    pub open_folder_prompt: &'static str,
    pub folder_pick_failed: fn(&str) -> String,
    pub enter_host_address: &'static str,
    pub library_unavailable: &'static str,
    pub scan_searching: &'static str,
    pub scan_progress: fn(usize, usize) -> String,
    pub scan_heading: &'static str,
    pub scan_empty_heading: fn(&str) -> String,
    pub scan_empty_hint: &'static str,
    pub choose_another_folder: &'static str,
    pub back_to_start: &'static str,

    // Setup: welcome
    pub welcome_heading: &'static str,
    pub welcome_line_1: &'static str,
    pub welcome_line_2: &'static str,
    pub choose_folder: &'static str,
    pub connect_other_device: &'static str,

    // Setup: connection dialog
    pub confirm_title: fn(&str) -> String,
    pub confirm_subtitle: fn(&str) -> String,
    pub edit_address: &'static str,
    pub connect_title: &'static str,
    pub connect_subtitle: &'static str,
    pub how_to_open: &'static str,
    pub connecting: &'static str,
    pub connect: &'static str,
    pub checking: &'static str,
    pub check_library: &'static str,

    // Library settings
    pub library_folder_here: &'static str,
    pub library_connected: &'static str,
    pub track_total_label: &'static str,
    pub share_title: &'static str,
    pub share_hint: &'static str,
    pub show_setup: &'static str,
    pub settings_busy: &'static str,

    // Guides
    pub share_subtitle: &'static str,
    pub share_steps: [(&'static str, &'static str); 3],
    pub share_back: &'static str,
    pub help_subtitle: &'static str,
    pub help_steps: [(&'static str, &'static str); 3],
    pub help_back: &'static str,

    // Track and album actions
    pub play_next: &'static str,
    pub add_to_queue: &'static str,
    pub add_favorite: &'static str,
    pub remove_favorite: &'static str,
    pub cancel_save: fn(SaveScope) -> &'static str,
    pub saving_status: fn(SaveScope, usize, usize) -> String,
    pub save_waiting_wifi: &'static str,
    pub save_resumes_online: &'static str,
    pub withdraw_save_request: &'static str,
    pub remove_from_device: &'static str,
    pub save_now: &'static str,
    pub retry_save: &'static str,
    pub save_to_device: &'static str,
    pub transfer_busy: &'static str,
    pub cancel_save_body: fn(usize) -> String,
    pub remove_heading: &'static str,
    pub remove_body: fn(usize, bool) -> String,
    pub stop_saving: &'static str,
    pub remove_saved: &'static str,
    pub shuffle_play: &'static str,
    pub save_remaining: &'static str,
    pub saved_of_total: fn(usize, usize) -> String,
    pub waiting_wifi_remaining: fn(usize) -> String,
    pub save_failed_summary: fn(usize, usize, usize, usize) -> String,
    pub offline_playable: fn(usize, usize) -> String,
    pub all_saved: fn(usize) -> String,
    pub saved_remaining: fn(usize, usize) -> String,
    pub grid_saved_all: fn(usize) -> String,
    pub grid_saved_partial: fn(usize, usize) -> String,

    // Browsing
    pub play_all: &'static str,
    pub sort_year_order: &'static str,
    pub newest_first: &'static str,
    pub oldest_first: &'static str,
    pub recently_added: &'static str,
    pub see_all_recent: &'static str,
    pub see_all: &'static str,
    pub no_lyrics: &'static str,
    pub date_added_unknown: &'static str,
    pub month_year: fn(i32, u32) -> String,
    pub year_label: fn(u16) -> String,
    pub year_unknown: &'static str,
    pub tracks_count: fn(usize) -> String,
    pub tracks_and_minutes: fn(usize, u64) -> String,
    pub minutes: fn(u64) -> String,
    pub minutes_seconds: fn(u64, u64) -> String,
    pub playlist_conflicted: &'static str,
    pub open_album_of: fn(&str) -> String,
    pub column_title: &'static str,
    pub column_artist: &'static str,
    pub column_album: &'static str,
    pub column_time: &'static str,
    pub track_unavailable: &'static str,
    pub track_saved: &'static str,
    pub track_saving: &'static str,
    pub track_waiting_wifi: &'static str,
    pub track_save_failed: &'static str,
    pub track_save_pending: &'static str,
    pub needs_connection: &'static str,
    pub track_menu: fn(&str, &str) -> String,
    pub remove_from_queue: &'static str,
    pub remove: &'static str,

    // Sidebar, toolbar and menus
    pub sidebar_library: &'static str,
    pub favorites: &'static str,
    pub saved_on_device: &'static str,
    pub recently_played: &'static str,
    pub albums: &'static str,
    pub artists: &'static str,
    pub songs: &'static str,
    pub hidden_albums: &'static str,
    pub this_pc: &'static str,
    pub library_settings: &'static str,
    pub playlists: &'static str,
    pub refresh_library: &'static str,
    pub settings: &'static str,
    pub sort: &'static str,
    pub sort_by: &'static str,
    pub sort_order: &'static str,
    pub ascending: &'static str,
    pub descending: &'static str,

    // Empty states
    pub choose_artist: &'static str,
    pub no_results_hint: &'static str,
    pub add_music_to_host: &'static str,
    pub no_albums: &'static str,
    pub favorites_empty: &'static str,
    pub saved_empty: &'static str,
    pub history_empty: &'static str,
    pub nothing_here: &'static str,

    // Player
    pub nothing_to_play: &'static str,
    pub no_saved_to_play: &'static str,
    pub not_saved_hint: &'static str,
    pub previous_track: &'static str,
    pub next_track: &'static str,
    pub cancel_preparing: &'static str,
    pub repeat_off: &'static str,
    pub repeat_all: &'static str,
    pub repeat_one: &'static str,
    pub volume_down: &'static str,
    pub volume_up: &'static str,
    pub choose_output: &'static str,
    pub output: &'static str,
    pub lyrics: &'static str,
    pub playback_queue: &'static str,
    pub queue: &'static str,
    pub choose_saved_track: &'static str,
    pub fetching_audio: &'static str,
    pub mini_failed: &'static str,
    pub mini_preparing: &'static str,

    // Background work and errors
    pub previous_library_shown: &'static str,
    pub listening_save_failed: fn(&str) -> String,
    pub host_timeout: &'static str,
    pub host_unreachable: &'static str,
    pub save_failures: fn(usize) -> String,
    pub audio_not_found: &'static str,
    pub connect_to_host: &'static str,
    pub audio_unavailable: &'static str,
    pub profile_in_use: &'static str,
    pub folder_open_failed: fn(&str, &str) -> String,
    pub unknown_artist: &'static str,
    pub unknown_album: &'static str,
    pub artist_separator: &'static str,
    pub saved_copy_unverified: &'static str,
    pub audio_open_failed: fn(&str) -> String,
    pub audio_play_failed: fn(&str) -> String,
    pub audio_engine_error: fn(&str) -> String,
    pub invalid_origin: &'static str,
    pub host_http: fn(u16) -> String,
    pub host_response_too_large: &'static str,
    pub library_info_missing: &'static str,
    pub unexpected_catalog_response: &'static str,
    pub host_library_changed: &'static str,
    pub catalog_mismatch: &'static str,
    pub audio_http: fn(u16) -> String,
    pub audio_size_mismatch: &'static str,
    pub audio_too_large: &'static str,
    pub audio_verification_failed: &'static str,
    pub invalid_artwork_id: &'static str,
    pub artwork_verification_failed: &'static str,
    pub catalog_alias_cycle: &'static str,
    pub catalog_identity_missing: &'static str,
    pub catalog_invalid_track: &'static str,
    pub stored_address_invalid: &'static str,
    pub version_unavailable: &'static str,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn language_tags_select_japanese_only_for_the_ja_primary_subtag() {
        assert_eq!(Locale::from_tag("ja-JP"), Locale::Ja);
        assert_eq!(Locale::from_tag("ja"), Locale::Ja);
        assert_eq!(Locale::from_tag("JA-jp"), Locale::Ja);
        assert_eq!(Locale::from_tag("ja_JP.UTF-8"), Locale::Ja);
        assert_eq!(Locale::from_tag("en-US"), Locale::En);
        assert_eq!(Locale::from_tag("fr-FR"), Locale::En);
        assert_eq!(Locale::from_tag(""), Locale::En);
        assert_eq!(Locale::from_tag("jam-JM"), Locale::En);
        assert_eq!(Locale::from_tag("C"), Locale::En);
    }

    #[test]
    fn override_accepts_only_supported_languages() {
        assert_eq!(Locale::from_override("ja"), Some(Locale::Ja));
        assert_eq!(Locale::from_override(" EN "), Some(Locale::En));
        assert_eq!(Locale::from_override("fr"), None);
        assert_eq!(Locale::from_override(""), None);
    }

    #[test]
    fn windows_language_ids_use_the_primary_language() {
        assert_eq!(Locale::from_langid(0x0411), Locale::Ja);
        assert_eq!(Locale::from_langid(0x0409), Locale::En);
        assert_eq!(Locale::from_langid(0x040c), Locale::En);
        assert_eq!(Locale::from_langid(0), Locale::En);
    }

    #[test]
    fn posix_variables_apply_in_priority_order_and_skip_empty_ones() {
        let value = |text: &str| Some(text.to_owned());
        assert_eq!(
            Locale::from_posix(&[value("en_US.UTF-8"), value("ja_JP.UTF-8"), None]),
            Locale::En
        );
        assert_eq!(
            Locale::from_posix(&[value(""), value("ja_JP.UTF-8"), value("en_US")]),
            Locale::Ja
        );
        assert_eq!(Locale::from_posix(&[None, None, None]), Locale::En);
    }

    #[test]
    fn tables_format_messages_in_each_language() {
        let en = strings_for(Locale::En);
        let ja = strings_for(Locale::Ja);
        assert_eq!((en.tracks_count)(1), "1 track");
        assert_eq!((en.tracks_count)(2), "2 tracks");
        assert_eq!((ja.tracks_count)(2), "2曲");
        assert_eq!((en.scan_progress)(3, 10), "3 of 10 tracks");
        assert_eq!((ja.scan_progress)(3, 10), "3 / 10 曲");
        assert_eq!((en.month_year)(2026, 3), "March 2026");
        assert_eq!((ja.month_year)(2026, 3), "2026年3月");
        assert_eq!(
            (en.saving_status)(SaveScope::Album, 3, 12),
            "Saving album  ·  3 of 12 tracks"
        );
        assert_eq!(
            (ja.saving_status)(SaveScope::Album, 3, 12),
            "アルバムを保存中  ·  3 / 12曲"
        );
        assert_eq!(
            (en.cancel_save)(SaveScope::Pending),
            "Stop saving unfinished tracks"
        );
        assert!((en.remove_body)(2, true).ends_with("The playing track will stop."));
        assert!(!(ja.remove_body)(2, false).contains("停止"));
    }

    #[test]
    fn fixed_messages_differ_between_languages() {
        let en = strings_for(Locale::En);
        let ja = strings_for(Locale::Ja);
        assert_eq!(en.app_title, ja.app_title);
        assert_eq!(en.play, "Play");
        assert_eq!(ja.play, "再生");
        assert_eq!(en.share_steps.len(), ja.share_steps.len());
        assert_eq!(en.help_steps.len(), ja.help_steps.len());
    }
}
