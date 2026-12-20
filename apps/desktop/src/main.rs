#[cfg(windows)]
mod backend;
mod i18n;
#[cfg(windows)]
mod icons;
mod model;
#[cfg(windows)]
mod profile;
#[cfg(windows)]
mod reader;
mod text_input;
mod ui;
#[cfg(windows)]
mod windows_player;

use gpui::{App, AppContext, Bounds, WindowBounds, WindowOptions, px, size};

fn main() {
    i18n::init();
    let app = gpui_platform::application();
    #[cfg(windows)]
    let app = app.with_assets(icons::Icons);
    app.run(|cx: &mut App| {
        text_input::bind_keys(cx);
        ui::bind_keys(cx);
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                #[cfg(windows)]
                backend::shutdown_all();
                cx.quit();
            }
        })
        .detach();
        let bounds = Bounds::centered(None, size(px(800.), px(640.)), cx);
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            window_min_size: Some(size(px(480.), px(400.))),
            titlebar: Some(gpui::TitlebarOptions {
                title: Some(i18n::strings().app_title.into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        #[cfg(windows)]
        if !std::env::args().any(|arg| arg == "--demo") {
            let bounds = Bounds::centered(None, size(px(1160.), px(800.)), cx);
            cx.open_window(
                WindowOptions {
                    window_bounds: Some(WindowBounds::Windowed(bounds)),
                    window_min_size: Some(size(px(640.), px(560.))),
                    ..options
                },
                |window, cx| cx.new(|cx| reader::Reader::new(window, cx)),
            )
            .expect("could not open Syncstr Desktop window");
            cx.activate(true);
            return;
        }
        cx.open_window(options, |window, cx| {
            cx.new(|cx| ui::Desktop::new(window, cx))
        })
        .expect("could not open Syncstr Desktop window");
        cx.activate(true);
    });
    #[cfg(windows)]
    backend::drain_workers();
}
