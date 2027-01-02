# Localization

The macOS, iPhone and iPad, Android and Windows GPUI apps show their text in English and Japanese. English is the source language and the fallback for every other locale. Each app follows the operating system's language setting and has no language setting of its own. The legacy Win32 cluster client and the headless CLI remain English only.

Write new user-visible text in English in the code and add the Japanese translation in the same change. Do not localize user data such as titles, artists, file names and host names, nor identifiers, log messages, example addresses, the product name or brand names.

## Apple platforms

- Strings live in one String Catalog, [`apps/macos/Localizable.xcstrings`](../apps/macos/Localizable.xcstrings), which both app targets include. The camera usage description lives in [`apps/ios/InfoPlist.xcstrings`](../apps/ios/InfoPlist.xcstrings).
- SwiftUI initializers that take a `LocalizedStringKey` localize string literals. Text built as a `String` uses `String(localized:)`. Use `Text(verbatim:)` for text that must not be translated.
- Counts that need English plural forms use plural variations in the catalog.
- Some enums keep their earlier Japanese raw values because those values are persisted; views show their `title` instead.
- Mac unit tests compile the shared sources without the catalog and assert English text. iPhone unit tests run inside the app and follow the test language, so shared tests look up expected text with `String(localized:)`. UI tests launch the app in Japanese and assert the Japanese labels.
- Choose the language on a Mac in System Settings > General > Language & Region > Applications, or on iPhone in Settings > Apps > Syncstr > Language. To launch a build in one language, pass `-AppleLanguages "(en)"` or `-AppleLanguages "(ja)"`.

To find untranslated keys, build with `SWIFT_EMIT_LOC_STRINGS=YES` and compare the keys in the `.stringsdata` files under the derived data `Build` folder with the catalog. `xcodebuild -exportLocalizations` extracts keys without type information and rewrites the catalog, so do not use it to check the catalog.

## Android

- English strings are in `res/values/strings.xml`, and Japanese strings are in `res/values-ja/strings.xml`. Both files use the same keys.
- `res/xml/locales_config.xml` lists the supported languages, so users can choose a language for the app on Android 13 and later. The build packages only the `en` and `ja` resources.

## Windows GPUI client

- [`apps/desktop/src/i18n.rs`](../apps/desktop/src/i18n.rs) defines a `Strings` struct with one field per message. `i18n/en.rs` and `i18n/ja.rs` each fill in the whole table, so a missing translation fails to compile. Messages with arguments are functions, so each language controls its own word order and plural forms.
- The language comes from the Windows display language. Other platforms read `LC_ALL`, `LC_MESSAGES` and `LANG`. Set `SYNCSTR_LANG=en` or `SYNCSTR_LANG=ja` to override it.
