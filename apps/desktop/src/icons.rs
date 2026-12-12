use gpui::{AssetSource, SharedString};
use std::borrow::Cow;
pub struct Icons;
impl AssetSource for Icons {
    fn load(&self, path: &str) -> gpui::Result<Option<Cow<'static, [u8]>>> {
        macro_rules! mac {
            ($name:literal) => {
                include_bytes!(concat!(
                    "../../macos/Assets.xcassets/",
                    $name,
                    ".imageset/icon.svg"
                ))
            };
        }
        macro_rules! ios {
            ($name:literal) => {
                include_bytes!(concat!(
                    "../../ios/Sources/Assets.xcassets/regen-",
                    $name,
                    ".imageset/icon.svg"
                ))
            };
        }
        let data: &[u8] = match path {
            "logo.svg" => include_bytes!("../assets/logo.svg"),
            "sleeves.svg" => include_bytes!("../assets/sleeves.svg"),
            "activity" => mac!("regen-activity"),
            "dots" => mac!("regen-dots"),
            "volume" => mac!("regen-volume"),
            "clock" => mac!("regen-clock"),
            "layers" => mac!("regen-layers"),
            "users" => mac!("regen-users"),
            "music" => mac!("regen-music"),
            "eye-off" => mac!("regen-eye-off"),
            "list" => mac!("regen-list"),
            "folder" => mac!("regen-folder"),
            "refresh" => mac!("regen-refresh"),
            "filled-play" => mac!("regen-filled-play"),
            "filled-pause" => mac!("regen-filled-pause"),
            "filled-skip-back" => mac!("regen-filled-skip-back"),
            "filled-skip-forward" => mac!("regen-filled-skip-forward"),
            "cloud-download" => mac!("regen-cloud-download"),
            "chevron-left" => mac!("regen-chevron-left"),
            "repeat" => mac!("regen-repeat"),
            "circle-alert" => mac!("regen-circle-alert"),
            "album-sort" => mac!("album-sort"),
            "search" => ios!("search"),
            "circle-check" => ios!("circle-check"),
            "settings" => ios!("settings"),
            "chevron-right" => ios!("chevron-right"),
            _ => return Ok(None),
        };
        Ok(Some(Cow::Borrowed(data)))
    }
    fn list(&self, _: &str) -> gpui::Result<Vec<SharedString>> {
        Ok(Vec::new())
    }
}
