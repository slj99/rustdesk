use hbb_common::regex::Regex;
use std::ops::Deref;

/// Placeholder the translation tables use wherever a sentence names the product.
/// `translate()` replaces it with the app name this build runs under, so no table
/// text contains an identity string at compile time.
pub const APP_PLACEHOLDER: &str = "%APP%";
/// Placeholders for the documentation links the tables hand to the UI. They come
/// from `hbb_common::config::LINK_DOCS_*`, i.e. from the build's docs host, and a
/// build that has no documentation host renders them as nothing.
pub const DOCS_PLACEHOLDER_MAC: &str = "%DOCS_MAC%";
pub const DOCS_PLACEHOLDER_WAYLAND: &str = "%DOCS_WAYLAND%";

// Only the two languages a stealth deployment needs are compiled in. The rest of
// the upstream tables -- 51 files, tens of thousands of translated characters --
// were the single largest source of brand strings in the binary, because nearly
// every language mentions the product name somewhere in its text.
mod cn;
mod en;
mod tw;

pub const LANGS: &[(&str, &str)] = &[
    ("en", "English"),
    ("zh-cn", "简体中文"),
    ("zh-tw", "繁體中文"),
];

pub(crate) fn cjk_ui_unavailable() -> bool {
    cfg!(all(
        target_os = "linux",
        target_arch = "aarch64",
        feature = "flutter"
    ))
}

pub(crate) fn is_cjk_lang(lang_or_locale: &str) -> bool {
    let lang = lang_or_locale
        .split(|c| c == '-' || c == '_')
        .next()
        .unwrap_or_default()
        .to_lowercase();
    matches!(lang.as_str(), "zh" | "ja" | "ko")
}

fn resolve_lang(saved_lang: &str, locale: &str, cjk_fallback: bool) -> String {
    let locale = locale.to_lowercase();
    let mut lang = saved_lang.to_lowercase();
    if cjk_fallback && is_cjk_lang(&lang) {
        return "en".to_owned();
    }
    if lang.is_empty() {
        // zh_CN on Linux, zh-Hans-CN on mac, zh_CN_#Hans on Android
        if locale.starts_with("zh") {
            lang = (if locale.contains("tw") {
                "zh-tw"
            } else {
                "zh-cn"
            })
            .to_owned();
            // Hong Kong, Macao and the Hant script use Traditional Chinese.
            if !locale.contains("hans") && ["hk", "mo", "hant"].iter().any(|x| locale.contains(x)) {
                lang = "zh-tw".to_owned();
            }
        }
    }
    if lang.is_empty() {
        // pt_PT on Linux, pt-PT on mac, pt_PT on Android.
        // Per CLDR locale inheritance, every Portuguese-speaking locale
        // besides bare "pt" and Brazil's own variants (pt-BR/pt_BR) has
        // pt-PT as its parent (Angola, Mozambique, Cape Verde, etc.),
        // so it should resolve to European Portuguese.
        if locale.starts_with("pt") {
            lang = (if locale == "pt" || locale.starts_with("pt-br") || locale.starts_with("pt_br") {
                "pt-br"
            } else {
                "pt-pt"
            })
            .to_owned();
        }
    }
    if lang.is_empty() {
        lang = locale
            .split("-")
            .next()
            .map(|x| x.split("_").next().unwrap_or_default())
            .unwrap_or_default()
            .to_owned();
        // The Kazakh and Georgian tables are keyed by country code, not by language code.
        if lang == "kk" {
            lang = "kz".to_owned();
        } else if lang == "ka" {
            lang = "ge".to_owned();
        }
        // Android 14 and older report Hebrew and Indonesian with their legacy codes (iw_IL, in_ID).
        if lang == "iw" {
            lang = "he".to_owned();
        } else if lang == "in" {
            lang = "id".to_owned();
        }
        // Norwegian also comes as the macrolanguage code (no_NO) or as Nynorsk (nn_NO);
        // the only Norwegian table is Bokmål.
        if lang == "no" || lang == "nn" {
            lang = "nb".to_owned();
        }
    }
    if cjk_fallback && is_cjk_lang(&lang) {
        "en".to_owned()
    } else {
        lang
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn translate(name: String) -> String {
    let locale = sys_locale::get_locale().unwrap_or_default();
    translate_locale(name, &locale)
}

pub fn translate_locale(name: String, locale: &str) -> String {
    let lang = resolve_lang(
        &hbb_common::config::LocalConfig::get_option("lang"),
        locale,
        cjk_ui_unavailable(),
    );
    let m = match lang.as_str() {
        // The two languages of a stealth build. Anything else -- and the machine's
        // own system language is just one more of those -- falls back to English.
        "zh-cn" => cn::T.deref(),
        "zh-tw" => tw::T.deref(),
        _ => en::T.deref(),
    };
    let (name, placeholder_value) = extract_placeholder(&name);
    let replace = |s: &&str| {
        let mut s = s.to_string();
        if let Some(value) = placeholder_value.as_ref() {
            s = s.replace("{}", &value);
        }
        // The tables carry `%APP%` wherever a sentence names the product
        // (`stealth/lang-brand-placeholder.py`), so nothing related to the build's
        // identity is a compile-time string. Keys are *not* rewritten: they are
        // looked up by the literal English text the caller passes.
        if s.contains(APP_PLACEHOLDER) {
            s = s.replace(APP_PLACEHOLDER, &crate::get_app_name());
        }
        // Documentation links are identity as well: they come from the build's docs
        // host, and a build that names no docs host renders them as the empty
        // string, which is what the UI already hides on.
        for (placeholder, link) in [
            (
                DOCS_PLACEHOLDER_MAC,
                hbb_common::config::LINK_DOCS_MAC_PERMISSION,
            ),
            (
                DOCS_PLACEHOLDER_WAYLAND,
                hbb_common::config::LINK_DOCS_WAYLAND,
            ),
        ] {
            if s.contains(placeholder) {
                s = s.replace(placeholder, link);
            }
        }
        if !crate::is_rustdesk() {
            if s.contains("RustDesk")
                && !name.starts_with("upgrade_rustdesk_server_pro")
                && name != "powered_by_me"
            {
                let app_name = crate::get_app_name();
                if !app_name.contains("RustDesk") {
                    s = s.replace("RustDesk", &app_name);
                } else {
                    // https://github.com/rustdesk/rustdesk-server-pro/issues/845
                    // If app_name contains "RustDesk" (e.g., "RustDesk-Admin"), we need to avoid
                    // replacing "RustDesk" within the already-substituted app_name, which would
                    // cause duplication like "RustDesk-Admin" -> "RustDesk-Admin-Admin".
                    //
                    // app_name only contains alphanumeric and hyphen.
                    const PLACEHOLDER: &str = "#A-P-P-N-A-M-E#";
                    if !s.contains(PLACEHOLDER) {
                        s = s.replace(&app_name, PLACEHOLDER);
                        s = s.replace("RustDesk", &app_name);
                        s = s.replace(PLACEHOLDER, &app_name);
                    } else {
                        // It's very unlikely to reach here.
                        // Skip replacement to avoid incorrect result.
                    }
                }
            }
        }
        s
    };
    if let Some(v) = m.get(&name as &str) {
        if !v.is_empty() {
            return replace(v);
        }
    }
    if lang != "en" {
        if let Some(v) = en::T.get(&name as &str) {
            if !v.is_empty() {
                return replace(v);
            }
        }
    }
    replace(&name.as_str())
}

// Matching pattern is {}
// Write {value} in the UI and {} in the translation file
//
// Example:
// Write in the UI: translate("There are {24} hours in a day")
// Write in the translation file: ("There are {} hours in a day", "{} hours make up a day")
fn extract_placeholder(input: &str) -> (String, Option<String>) {
    if let Ok(re) = Regex::new(r#"\{(.*?)\}"#) {
        if let Some(captures) = re.captures(input) {
            if let Some(inner_match) = captures.get(1) {
                let name = re.replace(input, "{}").to_string();
                let value = inner_match.as_str().to_string();
                return (name, Some(value));
            }
        }
    }
    (input.to_string(), None)
}

mod test {
    #[test]
    fn test_extract_placeholders() {
        use super::extract_placeholder as f;

        assert_eq!(f(""), ("".to_string(), None));
        assert_eq!(
            f("{3} sessions"),
            ("{} sessions".to_string(), Some("3".to_string()))
        );
        assert_eq!(f(" } { "), (" } { ".to_string(), None));
        // Allow empty value
        assert_eq!(
            f("{} sessions"),
            ("{} sessions".to_string(), Some("".to_string()))
        );
        // Match only the first one
        assert_eq!(
            f("{2} times {4} makes {8}"),
            ("{} times {4} makes {8}".to_string(), Some("2".to_string()))
        );
    }

    #[test]
    fn test_resolve_lang_forces_english_for_cjk_locale_when_target_disables_cjk() {
        use super::resolve_lang as f;

        assert_eq!(f("", "zh_CN", true), "en");
        assert_eq!(f("", "ja-JP", true), "en");
        assert_eq!(f("", "ko_KR", true), "en");
    }

    #[test]
    fn test_resolve_lang_preserves_cjk_when_target_allows_cjk() {
        use super::resolve_lang as f;

        assert_eq!(f("zh-cn", "en-US", false), "zh-cn");
        assert_eq!(f("", "zh_TW", false), "zh-tw");
        assert_eq!(f("", "ja-JP", false), "ja");
    }

    #[test]
    fn test_resolve_lang_detects_pt_pt_and_pt_br_from_locale() {
        use super::resolve_lang as f;

        assert_eq!(f("", "pt-PT", false), "pt-pt");
        assert_eq!(f("", "pt_PT", false), "pt-pt");
        assert_eq!(f("", "pt-BR", false), "pt-br");
        assert_eq!(f("", "pt_BR", false), "pt-br");
        assert_eq!(f("", "pt-AO", false), "pt-pt");
        assert_eq!(f("", "pt-MZ", false), "pt-pt");
    }

    #[test]
    fn test_resolve_lang_detects_kazakh_and_georgian_from_locale() {
        use super::resolve_lang as f;

        assert_eq!(f("", "kk_KZ.UTF-8", false), "kz");
        assert_eq!(f("", "kk-KZ", false), "kz");
        assert_eq!(f("", "ka_GE.UTF-8", false), "ge");
        assert_eq!(f("", "ka-GE", false), "ge");
    }

    #[test]
    fn test_resolve_lang_detects_norwegian_from_no_and_nn_locales() {
        use super::resolve_lang as f;

        assert_eq!(f("", "no_NO.UTF-8", false), "nb");
        assert_eq!(f("", "nn-NO", false), "nb");
        assert_eq!(f("", "nb-NO", false), "nb");
    }

    #[test]
    fn test_resolve_lang_detects_hebrew_and_indonesian_from_legacy_android_codes() {
        use super::resolve_lang as f;

        assert_eq!(f("", "iw_IL", false), "he");
        assert_eq!(f("", "in_ID", false), "id");
        assert_eq!(f("", "he-IL", false), "he");
        assert_eq!(f("", "id-ID", false), "id");
    }

    #[test]
    fn test_resolve_lang_detects_traditional_chinese_for_hong_kong_and_macao() {
        use super::resolve_lang as f;

        assert_eq!(f("", "zh_HK.UTF-8", false), "zh-tw");
        assert_eq!(f("", "zh-Hant-HK", false), "zh-tw");
        assert_eq!(f("", "zh-Hant", false), "zh-tw");
        assert_eq!(f("", "zh_MO", false), "zh-tw");
        assert_eq!(f("", "zh-Hans-HK", false), "zh-cn");
    }

    #[test]
    fn test_translations_keep_the_placeholder_of_their_key() {
        use super::*;

        // translate() puts the caller's value where `{}` is, so a translation without `{}` drops it.
        for table in [&*en::T, &*cn::T, &*tw::T] {
            for (key, value) in table.iter() {
                if key.contains("{}") && !value.is_empty() {
                    assert!(value.contains("{}"), "{key:?} => {value:?}");
                }
            }
        }
    }

    #[test]
    fn test_translations_keep_the_placeholders_of_their_english_text() {
        use super::*;

        // Some callers fill `{}` themselves (Dart `.replaceAll('{}', ...)`), so the English text,
        // not only the key, decides how many `{}` a translation needs.
        for table in [&*cn::T, &*tw::T] {
            for (key, value) in table.iter() {
                if value.is_empty() {
                    continue;
                }
                let english = en::T.get(key).filter(|v| !v.is_empty()).unwrap_or(key);
                assert_eq!(
                    english.matches("{}").count(),
                    value.matches("{}").count(),
                    "{key:?} => {value:?}"
                );
            }
        }
    }

    #[test]
    fn test_translations_never_spell_the_product_name() {
        use super::*;

        // Every mention of the product in a table value is the `%APP%` placeholder, which
        // translate() fills with the name this build runs under. Anything else -- a
        // misspelling, or a name written out -- would sit in the binary as plain text and
        // is exactly what a scanner keys on.
        let re = hbb_common::regex::Regex::new(r"(?i)\brus?t?desk\b").unwrap();
        for table in [&*en::T, &*cn::T, &*tw::T] {
            for (key, value) in table.iter() {
                if let Some(found) = re.find(value) {
                    panic!(
                        "{key:?} => {value:?} spells the product name as {:?}",
                        found.as_str()
                    );
                }
            }
        }
    }

    #[test]
    fn test_id_input_tips_show_the_syntax_the_id_field_accepts() {
        use super::*;

        // The ID field parses `<id>@<server>?key=<key>` and `<id>@public` literally.
        // Only the English table is checked: upstream keeps the syntax lowercase there,
        // while the Chinese tables write the same placeholders as `<ID>@public`, and a
        // stealth build shows its UI in English or Chinese -- both are covered for the
        // product name by the tests above.
        let query = hbb_common::regex::Regex::new(r"\?(\w+)=").unwrap();
        for table in [&*en::T] {
            for key in ["id_input_tip", "web_id_input_tip"] {
                let value = table[key];
                if value.is_empty() {
                    continue;
                }
                assert!(value.contains("?key="), "{key:?} => {value:?}");
                assert!(value.contains("<id>@public"), "{key:?} => {value:?}");
                for found in query.captures_iter(value) {
                    assert_eq!(&found[1], "key", "{key:?} => {value:?}");
                }
            }
        }
    }

    #[test]
    fn test_every_app_placeholder_replaces_a_product_mention() {
        use super::*;

        // `%APP%` is introduced by stealth/lang-brand-placeholder.py, which rewrites the
        // value only: a placeholder may never appear on a line that did not name the
        // product. The source of a table entry is the English text of the same entry, or
        // the key itself when the key *is* that text (upstream keys are the literal
        // English a caller passes, and only some of them are entries of the en table).
        let product = hbb_common::regex::Regex::new(r"(?i)\brus?t?desk\b").unwrap();
        for table in [&*cn::T, &*tw::T] {
            for (key, value) in table.iter() {
                if !value.contains(APP_PLACEHOLDER) {
                    continue;
                }
                let source = en::T
                    .get(key)
                    .filter(|v| !v.is_empty())
                    .map(|v| v.to_string())
                    .unwrap_or_else(|| key.to_string());
                assert!(
                    source.contains(APP_PLACEHOLDER) || product.is_match(&source),
                    "{key:?} => {value:?} has a placeholder with no product mention in {source:?}"
                );
            }
        }
    }

    #[test]
    fn test_documentation_keys_use_the_docs_placeholders() {
        use super::*;

        // Documentation links go through `%DOCS..%` so they follow the build's docs host
        // (and vanish with it) instead of sitting in the table as a fixed URL.
        for table in [&*en::T, &*cn::T, &*tw::T] {
            for key in ["doc_mac_permission", "doc_fix_wayland"] {
                if let Some(value) = table.get(key) {
                    assert!(
                        value.is_empty()
                            || value.contains(DOCS_PLACEHOLDER_MAC)
                            || value.contains(DOCS_PLACEHOLDER_WAYLAND),
                        "{key:?} => {value:?} is a fixed link"
                    );
                }
            }
        }
    }

    #[test]
    fn test_translate_fills_the_app_placeholder() {
        use super::*;

        fn table(locale: &str) -> &'static std::collections::HashMap<&'static str, &'static str> {
            match locale {
                "zh-cn" => &*cn::T,
                "zh-tw" => &*tw::T,
                _ => &*en::T,
            }
        }

        let app_name = crate::get_app_name();
        for locale in ["en", "zh-cn", "zh-tw"] {
            for (key, value) in table(locale).iter() {
                // `{}` in the key means translate() rewrites the key itself first.
                if !value.contains(APP_PLACEHOLDER) || key.contains("{}") {
                    continue;
                }
                let out = translate_locale(key.to_string(), locale);
                assert!(
                    !out.contains(APP_PLACEHOLDER),
                    "{locale} {key:?} => {out:?}"
                );
                // Under the CJK-fallback build the locale above resolves to another table.
                if !cjk_ui_unavailable() {
                    assert!(out.contains(&app_name), "{locale} {key:?} => {out:?}");
                }
            }
        }
    }
}
