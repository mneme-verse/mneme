use std::borrow::Cow;
use std::sync::LazyLock;

use html_escape::decode_html_entities;
use regex::Regex;
use tl::{HTMLTag, Node, Parser, ParserOptions, VDom};

use crate::lang::WikisourceLang;

static RE_YEAR: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\b(1[4-9]\d{2}|20\d{2})\b").unwrap());
static RE_CAT_YEAR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:Категория:)?(?:Поэзия|Литература|Стихотворения)\s+(\d{4})\s+года$").unwrap()
});
static RE_EN_CAT_YEAR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:Category:)?(1[4-9]\d{2}|20\d{2})\s+(?:works|poems|poetry)$").unwrap()
});
static RE_AUTHOR_PREFIX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:автор|author|by)[:\s]+").unwrap());
static RE_TRAILING_AUTHOR_PAREN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s*\([^)]*\)\s*$").unwrap());
static RE_WIKI_AUTHOR_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)\|\s*АВТОР\s*=\s*([^\n|]+)").unwrap());
static RE_WIKI_DATE_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)\|\s*ДАТАСОЗДАНИЯ\s*=\s*([^\n|]+)").unwrap());
static RE_EN_WIKI_AUTHOR_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\|\s*(?:override_)?author\s*=\s*([^\n|}]+)").unwrap());
static RE_EN_WIKI_SECTION_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\|\s*section\s*=\s*([^\n|}]+)").unwrap());
static RE_EN_WIKI_YEAR_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\|\s*year\s*=\s*([^\n|}]+)").unwrap());
static RE_WIKI_LINK: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\[\[(?:[^|\]]*\|)?([^\]]+)\]\]").unwrap());
static RE_WIKI_EMPHASIS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"'{2,5}").unwrap());
static RE_LIFE_DATES: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\(\s*(\d{3,4})\s*[—–\-]\s*(\d{3,4})\s*\)").unwrap());
static RE_SINGLE_DIED: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(?:ум\.|†|\bd\.)\s*(\d{3,4})").unwrap());
static RE_SINGLE_BORN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\bb\.\s*(\d{3,4})").unwrap());
static RE_MULTI_SPACE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[ \t]+").unwrap());
static RE_NON_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^а-яa-z0-9]+").unwrap());
static RE_BR_TAG: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)<br(?:\s[^>]*)?/?>").unwrap());
static RE_STRIP_MARKER: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"\x7f?'"`UNIQ--[a-zA-Z0-9_-]+-QINU`"'\x7f?"#).unwrap());
static RE_GAP_EM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(?:inline-size|width)\s*:\s*(\d+(?:\.\d+)?)\s*em").unwrap());

const SKIP_CLASSES: &[&str] = &[
    "ws-noexport",
    "pagenumber",
    "pagenum",
    "ws-pagenum",
    "pagenum-inner",
    "linenum",
    "mw-editsection",
    "reference",
    "mw-references-wrap",
    "reflist",
    "footnotetext",
    "noprint",
    "mw-empty-elt",
    "poem-title",
    "wst-header",
    "wst-header-structure",
    "header_notes",
    "licenseContainer",
    "licensetpl",
    "plainSister",
    "wst-pline",
    "wst-sidenote",
    "wst-sidenote-inner",
    "sidenote",
    "wst-rh",
    "running-header",
];

/// Strips Parsoid `data-mw` and `data-parsoid` attributes before parsing with `tl`.
///
/// Parsoid embeds raw JSON containing unescaped `>` characters inside these
/// attributes, which can prematurely close surrounding `<div class="poem">` tags
/// in non-full-HTML5 parsers.
pub(crate) fn strip_parsoid_data_attrs(html: &str) -> String {
    let bytes = html.as_bytes();
    let mut out = String::with_capacity(html.len());
    let mut i = 0;
    let mut copy_from = 0;

    while i < bytes.len() {
        let matched_len = if bytes[i] == b'd' && i > 0 && bytes[i - 1].is_ascii_whitespace() {
            if bytes[i..].starts_with(b"data-mw=") {
                Some(b"data-mw=".len())
            } else if bytes[i..].starts_with(b"data-parsoid=") {
                Some(b"data-parsoid=".len())
            } else {
                None
            }
        } else {
            None
        };

        if let Some(attr_len) = matched_len {
            let quote_pos = i + attr_len;
            if quote_pos < bytes.len() && (bytes[quote_pos] == b'"' || bytes[quote_pos] == b'\'') {
                let quote = bytes[quote_pos];
                let mut j = quote_pos + 1;
                while j < bytes.len() && bytes[j] != quote {
                    j += 1;
                }
                if j < bytes.len() {
                    out.push_str(&html[copy_from..i]);
                    i = j + 1;
                    copy_from = i;
                    continue;
                }
            }
        }
        i += 1;
    }

    out.push_str(&html[copy_from..]);
    out
}

/// Expands void `<br>` / `<br/>` tags into `<br></br>` so `tl` keeps enclosing
/// elements like `<span id="ws-title">` properly scoped.
pub(crate) fn normalize_br_tags(html: &str) -> Cow<'_, str> {
    RE_BR_TAG.replace_all(html, "<br></br>")
}

/// Quick check before admitting an English subpage as a deferred poetry candidate.
pub fn has_poem_markup(html: &str) -> bool {
    html.contains("class=\"poem")
        || html.contains(" poem")
        || html.contains("wst-poem")
        || html.contains("wst-block-center")
        || html.contains("prp-pages-output")
}

/// Lightweight header metadata used to index English parent collection pages.
#[derive(Debug, Clone, Default)]
pub struct ParentHeaderMeta {
    pub author_name: Option<String>,
    pub inline_born: Option<i32>,
    pub inline_died: Option<i32>,
    pub year: Option<i32>,
}

/// Metadata and stanzas extracted from a single Parsoid HTML article.
#[derive(Debug, Clone, Default)]
pub struct ExtractedHtml {
    pub title: String,
    pub author_name: String,
    pub inline_born: Option<i32>,
    pub inline_died: Option<i32>,
    pub year_created: Option<i32>,
    pub pd_year: Option<i32>,
    pub quality: i32,
    pub stanzas: Vec<Vec<String>>,
    pub is_translation: bool,
}

#[allow(dead_code)]
pub fn extract_from_article(
    page_name: &str,
    html: &str,
    wikitext: Option<&str>,
    categories: &[String],
) -> Option<ExtractedHtml> {
    extract_from_article_for_lang(page_name, html, wikitext, categories, WikisourceLang::Ru)
}

/// Extracts only author/year metadata from an English page header without walking verse bodies.
pub fn extract_header_meta_en(
    html: Option<&str>,
    wikitext: Option<&str>,
    categories: &[String],
) -> ParentHeaderMeta {
    let mut author_name = None;
    let mut inline_born = None;
    let mut inline_died = None;
    let mut year = None;

    if let Some(html_str) = html {
        let stripped = strip_parsoid_data_attrs(html_str);
        let normalized = normalize_br_tags(&stripped);
        if let Ok(dom) = tl::parse(&normalized, ParserOptions::default()) {
            let parser = dom.parser();
            let (a, b, d) = extract_author(&dom, parser);
            if !a.is_empty() {
                author_name = Some(a);
            }
            inline_born = b;
            inline_died = d;
            year = extract_year(&dom, parser, wikitext, categories, WikisourceLang::En);
        }
    }

    if let Some(wt) = wikitext {
        let (wt_author, wt_born, wt_died) = extract_author_from_wikitext(wt, WikisourceLang::En);
        if author_name.is_none() {
            author_name = wt_author;
        }
        if inline_born.is_none() {
            inline_born = wt_born;
        }
        if inline_died.is_none() {
            inline_died = wt_died;
        }
        if year.is_none()
            && let Some(caps) = RE_EN_WIKI_YEAR_PARAM.captures(wt)
        {
            year = find_year(&caps[1]);
        }
    }

    if year.is_none() {
        for cat in categories {
            if let Some(caps) = RE_EN_CAT_YEAR.captures(cat)
                && let Ok(y) = caps[1].parse::<i32>()
            {
                year = Some(y);
                break;
            }
        }
    }

    ParentHeaderMeta {
        author_name,
        inline_born,
        inline_died,
        year,
    }
}

pub fn extract_from_article_for_lang(
    page_name: &str,
    html: &str,
    wikitext: Option<&str>,
    categories: &[String],
    lang: WikisourceLang,
) -> Option<ExtractedHtml> {
    let stripped = strip_parsoid_data_attrs(html);
    let normalized = normalize_br_tags(&stripped);
    let dom = tl::parse(&normalized, ParserOptions::default()).ok()?;
    let parser = dom.parser();

    let mut title = extract_title(&dom, parser, page_name, wikitext, lang);
    let (mut author_name, mut inline_born, mut inline_died) = extract_author(&dom, parser);

    if let Some(wt) = wikitext {
        let (wt_author, wt_born, wt_died) = extract_author_from_wikitext(wt, lang);
        if author_name.is_empty()
            && let Some(a) = wt_author
        {
            author_name = a;
        }
        if inline_born.is_none() {
            inline_born = wt_born;
        }
        if inline_died.is_none() {
            inline_died = wt_died;
        }
    }

    let is_translation =
        lang == WikisourceLang::En && has_en_translation_in_header(&dom, parser, wikitext);

    if lang == WikisourceLang::En {
        title = clean_en_title(&title, page_name, &author_name);
    }

    // Russian requires an author directly on the page; English subpages may inherit it in Pass 2.
    if title.is_empty() || (lang == WikisourceLang::Ru && author_name.is_empty()) {
        return None;
    }

    let (year_created, pd_year) = extract_years(&dom, parser, wikitext, categories, lang);
    let quality = extract_quality_for_lang(categories, html, lang);
    let mut stanzas = extract_stanzas(&dom, parser, &title);
    let from_poem_div = !stanzas.is_empty();

    if stanzas.is_empty() && lang == WikisourceLang::En {
        stanzas = extract_en_proofread_fallback(&dom, parser, &title);
    }

    if lang == WikisourceLang::En && from_poem_div {
        let poem_chars: usize = stanzas
            .iter()
            .flat_map(|s| s.iter())
            .map(|l| l.chars().count())
            .sum();
        let non_poem_prose_chars = count_en_non_poem_prose_chars(&dom, parser);
        if non_poem_prose_chars >= 1500 && poem_chars.saturating_mul(5) < non_poem_prose_chars {
            return None;
        }
    }

    if stanzas.is_empty() && !is_translation {
        return None;
    }

    Some(ExtractedHtml {
        title,
        author_name,
        inline_born,
        inline_died,
        year_created,
        pd_year,
        quality,
        stanzas,
        is_translation,
    })
}

fn has_en_translation_in_header(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    wikitext: Option<&str>,
) -> bool {
    for id in ["header_section_text", "ws-author", "header_author_text"] {
        if let Some(handle) = dom.get_element_by_id(id)
            && let Some(node) = handle.get(parser)
            && collect_plain_text(node, parser)
                .to_lowercase()
                .contains("translated by")
        {
            return true;
        }
    }
    for node in dom.nodes() {
        let Some(tag) = node.as_tag() else { continue };
        if (has_class(tag, "header-section-text") || has_class(tag, "contributor-text"))
            && collect_plain_text_from_tag(tag, parser)
                .to_lowercase()
                .contains("translated by")
        {
            return true;
        }
    }
    if let Some(wt) = wikitext {
        let lower = wt.to_lowercase();
        if let Some(caps) = RE_EN_WIKI_SECTION_PARAM.captures(wt)
            && caps[1].to_lowercase().contains("translated by")
        {
            return true;
        }
        // Check header `| notes = ...` line for explicit "translated by".
        for line in lower.lines() {
            let trimmed = line.trim_start();
            if (trimmed.starts_with("| notes") || trimmed.starts_with("|notes"))
                && trimmed.contains("translated by")
            {
                return true;
            }
        }
    }
    false
}

fn clean_en_title(raw_title: &str, page_name: &str, author_name: &str) -> String {
    let mut t = raw_title.trim().to_string();

    // Strip trailing ", translated by ..." if any leaked through.
    if let Some(idx) = t.to_lowercase().find(", translated by ") {
        t.truncate(idx);
    } else if let Some(idx) = t.to_lowercase().find(" translated by ") {
        t.truncate(idx);
    }

    // Strip trailing " by <Author>" when it matches the extracted author name.
    if !author_name.is_empty() {
        let suffix = format!(" by {}", author_name.trim());
        if t.len() > suffix.len() && t.to_lowercase().ends_with(&suffix.to_lowercase()) {
            t.truncate(t.len() - suffix.len());
        }
    }

    // Strip leading parent path segment (e.g. "Hesperides To His Muse" on ".../Hesperides/To His Muse",
    // "The Text: Sonnet 18" on ".../Text/Sonnet 18", or "Part 1, Canto 19" on ".../Part 1/Canto 19").
    let parts: Vec<&str> = page_name.split('/').map(str::trim).collect();
    if parts.len() >= 3 {
        let parent = parts[parts.len() - 2];
        let last = parts[parts.len() - 1];
        if !parent.is_empty() && !last.to_lowercase().starts_with(&parent.to_lowercase()) {
            let the_parent = format!("The {parent}");
            for prefix in [the_parent.as_str(), parent] {
                if let Some(rest) = strip_prefix_with_separator(&t, prefix)
                    && !rest.is_empty()
                {
                    t = rest.to_string();
                    break;
                }
            }
        }
    }

    let trimmed_sep = t.trim_start_matches([',', ';', ':']);
    if trimmed_sep.len() < t.len() {
        let rest = trimmed_sep.trim_start();
        if !rest.is_empty() {
            t = rest.to_string();
        }
    }

    t.trim().to_string()
}

fn strip_prefix_with_separator<'a>(text: &'a str, prefix: &str) -> Option<&'a str> {
    let prefix_chars = prefix.chars().count();
    let (byte_end, _) = text.char_indices().nth(prefix_chars)?;
    if !text[..byte_end].eq_ignore_ascii_case(prefix)
        && text[..byte_end].to_lowercase() != prefix.to_lowercase()
    {
        return None;
    }
    let after = &text[byte_end..];
    let first_after = after.chars().next()?;
    let is_sep =
        |c: char| c.is_whitespace() || matches!(c, ':' | ',' | ';' | '—' | '–' | '-' | '/');
    if !is_sep(first_after) {
        return None;
    }
    Some(after.trim_start_matches(is_sep))
}

fn extract_title(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    page_name: &str,
    wikitext: Option<&str>,
    lang: WikisourceLang,
) -> String {
    if lang == WikisourceLang::En && page_name.contains('/') {
        if let Some(section) = extract_en_subpage_section(dom, parser, page_name, wikitext) {
            return section;
        }
        return clean_en_subpage_title(page_name);
    }

    for id in ["ws-title", "header_title_text"] {
        if let Some(handle) = dom.get_element_by_id(id)
            && let Some(node) = handle.get(parser)
        {
            let text = clean_inline_text(&collect_plain_text(node, parser));
            if is_valid_title_text(&text, lang) {
                return text;
            }
        }
    }
    clean_page_name_as_title(page_name)
}

fn is_valid_title_text(text: &str, lang: WikisourceLang) -> bool {
    if text.is_empty() || text.chars().count() > 180 {
        return false;
    }
    if text == "../" || text == ".." {
        return false;
    }
    match lang {
        WikisourceLang::Ru => !text.contains("автор ") && !text.contains("Дата создания:"),
        WikisourceLang::En => {
            let lower = text.to_lowercase();
            !lower.starts_with("by ") && !lower.contains("published:")
        }
    }
}

fn collect_en_section_text(tag: &HTMLTag<'_>, parser: &Parser<'_>, out: &mut String) {
    for child in tag.children().top().iter() {
        let Some(node) = child.get(parser) else {
            continue;
        };
        match node {
            Node::Raw(bytes) => out.push_str(&bytes.as_utf8_str()),
            Node::Comment(_) => {}
            Node::Tag(t) => {
                if has_class(t, "contributor-text") {
                    continue;
                }
                let raw_name = t.name().as_utf8_str();
                let name = raw_name.trim_end_matches('/');
                if name.eq_ignore_ascii_case("style") || name.eq_ignore_ascii_case("script") {
                    continue;
                }
                if name.eq_ignore_ascii_case("br") {
                    out.push('\n');
                    continue;
                }
                collect_en_section_text(t, parser, out);
            }
        }
    }
}

fn pick_en_section_segment(raw_multiline: &str, page_name: &str) -> Option<String> {
    let segments: Vec<String> = raw_multiline
        .split('\n')
        .map(clean_inline_text)
        .filter(|s| !s.is_empty())
        .collect();
    if segments.is_empty() {
        return None;
    }
    if segments.len() == 1 {
        return is_valid_title_text(&segments[0], WikisourceLang::En).then(|| segments[0].clone());
    }
    let last_path_norm = norm_cmp(&clean_en_subpage_title(page_name));
    if !last_path_norm.is_empty() {
        for seg in segments.iter().rev() {
            if norm_cmp(seg) == last_path_norm && is_valid_title_text(seg, WikisourceLang::En) {
                return Some(seg.clone());
            }
        }
    }
    if page_name.matches('/').count() >= 2
        && let Some(last) = segments.last()
        && is_valid_title_text(last, WikisourceLang::En)
    {
        return Some(last.clone());
    }
    let joined = clean_inline_text(&segments.join(" "));
    is_valid_title_text(&joined, WikisourceLang::En).then_some(joined)
}

fn extract_en_subpage_section(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    page_name: &str,
    wikitext: Option<&str>,
) -> Option<String> {
    if let Some(handle) = dom.get_element_by_id("header_section_text")
        && let Some(tag) = handle.get(parser).and_then(Node::as_tag)
    {
        let mut buf = String::new();
        collect_en_section_text(tag, parser, &mut buf);
        if let Some(seg) = pick_en_section_segment(&buf, page_name) {
            return Some(seg);
        }
    }

    for node in dom.nodes() {
        let Some(tag) = node.as_tag() else { continue };
        if has_class(tag, "header-section-text") {
            let mut buf = String::new();
            collect_en_section_text(tag, parser, &mut buf);
            if let Some(seg) = pick_en_section_segment(&buf, page_name) {
                return Some(seg);
            }
        }
    }

    if let Some(wt) = wikitext
        && let Some(caps) = RE_EN_WIKI_SECTION_PARAM.captures(wt)
    {
        let unwrapped = RE_WIKI_LINK.replace_all(&caps[1], "$1");
        let de_emph = RE_WIKI_EMPHASIS.replace_all(&unwrapped, "");
        let cleaned = clean_inline_text(&de_emph);
        if is_valid_title_text(&cleaned, WikisourceLang::En) {
            return Some(cleaned);
        }
    }

    None
}

fn clean_en_subpage_title(page_name: &str) -> String {
    let last = page_name.rsplit('/').next().unwrap_or(page_name).trim();
    let stripped = RE_TRAILING_AUTHOR_PAREN.replace(last, "");
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        last.to_string()
    } else {
        trimmed.to_string()
    }
}

pub fn clean_page_name_as_title(page_name: &str) -> String {
    let base = page_name.split('/').next().unwrap_or(page_name).trim();
    let stripped = RE_TRAILING_AUTHOR_PAREN.replace(base, "");
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        base.to_string()
    } else {
        trimmed.to_string()
    }
}

fn extract_author(dom: &VDom<'_>, parser: &Parser<'_>) -> (String, Option<i32>, Option<i32>) {
    for id in ["ws-author", "header_author_text"] {
        if let Some(handle) = dom.get_element_by_id(id)
            && let Some(tag) = handle.get(parser).and_then(Node::as_tag)
        {
            // Prefer the inner link text (avoids "автор "/"by " prefix label and life dates).
            if let Some(link_text) = find_first_anchor_text(tag, parser) {
                let cleaned = clean_author_name(&link_text);
                if !cleaned.is_empty() {
                    let full = collect_plain_text_from_tag(tag, parser);
                    let (born, died) = parse_life_dates(&full);
                    return (cleaned, born, died);
                }
            }
            let full = collect_plain_text_from_tag(tag, parser);
            let (born, died) = parse_life_dates(&full);
            let cleaned = clean_author_name(&full);
            if !cleaned.is_empty() {
                return (cleaned, born, died);
            }
        }
    }
    (String::new(), None, None)
}

fn extract_author_from_wikitext(
    wt: &str,
    lang: WikisourceLang,
) -> (Option<String>, Option<i32>, Option<i32>) {
    let re = match lang {
        WikisourceLang::Ru => &*RE_WIKI_AUTHOR_PARAM,
        WikisourceLang::En => &*RE_EN_WIKI_AUTHOR_PARAM,
    };
    let Some(caps) = re.captures(wt) else {
        return (None, None, None);
    };
    let raw = caps[1].trim();
    let (born, died) = parse_life_dates(raw);
    let unwrapped = RE_WIKI_LINK.replace_all(raw, "$1");
    let cleaned = clean_author_name(&unwrapped);
    let author = if cleaned.is_empty() {
        None
    } else {
        Some(cleaned)
    };
    (author, born, died)
}

pub fn parse_life_dates(text: &str) -> (Option<i32>, Option<i32>) {
    if let Some(caps) = RE_LIFE_DATES.captures(text) {
        let born = caps[1].parse::<i32>().ok();
        let died = caps[2].parse::<i32>().ok();
        return (born, died);
    }
    let born = RE_SINGLE_BORN
        .captures(text)
        .and_then(|c| c[1].parse::<i32>().ok());
    let died = RE_SINGLE_DIED
        .captures(text)
        .and_then(|c| c[1].parse::<i32>().ok());
    (born, died)
}

pub fn clean_author_name(raw: &str) -> String {
    let s = clean_inline_text(raw);
    let s = RE_AUTHOR_PREFIX.replace(&s, "");
    let s = RE_LIFE_DATES.replace(&s, "");
    let s = RE_TRAILING_AUTHOR_PAREN.replace(&s, "");
    RE_MULTI_SPACE
        .replace_all(s.trim().trim_matches(','), " ")
        .trim()
        .to_string()
}

fn extract_year(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    wikitext: Option<&str>,
    categories: &[String],
    lang: WikisourceLang,
) -> Option<i32> {
    extract_years(dom, parser, wikitext, categories, lang).1
}

fn extract_year_from_ids(dom: &VDom<'_>, parser: &Parser<'_>, ids: &[&str]) -> Option<i32> {
    for id in ids {
        if let Some(handle) = dom.get_element_by_id(*id)
            && let Some(node) = handle.get(parser)
        {
            let txt = collect_plain_text(node, parser);
            if let Some(y) = find_year(&txt) {
                return Some(y);
            }
        }
    }
    None
}

fn extract_year_from_categories(categories: &[String], cat_re: &Regex) -> Option<i32> {
    for cat in categories {
        if let Some(caps) = cat_re.captures(cat)
            && let Ok(y) = caps[1].parse::<i32>()
        {
            return Some(y);
        }
    }
    None
}

fn extract_years(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    wikitext: Option<&str>,
    categories: &[String],
    lang: WikisourceLang,
) -> (Option<i32>, Option<i32>) {
    match lang {
        WikisourceLang::Ru => {
            let created = extract_year_from_ids(dom, parser, &["ws-created"]).or_else(|| {
                wikitext.and_then(|wt| {
                    RE_WIKI_DATE_PARAM
                        .captures(wt)
                        .and_then(|c| find_year(&c[1]))
                })
            });
            let published = extract_year_from_ids(dom, parser, &["ws-published"])
                .or_else(|| extract_year_from_categories(categories, &RE_CAT_YEAR));
            let resolved = created.or(published);
            (resolved, resolved)
        }
        WikisourceLang::En => {
            let year = extract_year_from_ids(
                dom,
                parser,
                &["ws-created", "ws-year", "ws-published", "header_year_text"],
            )
            .or_else(|| extract_year_from_categories(categories, &RE_EN_CAT_YEAR))
            .or_else(|| {
                wikitext.and_then(|wt| {
                    RE_EN_WIKI_YEAR_PARAM
                        .captures(wt)
                        .and_then(|c| find_year(&c[1]))
                })
            });
            (year, year)
        }
    }
}

fn find_year(text: &str) -> Option<i32> {
    RE_YEAR
        .find(text)
        .and_then(|m| m.as_str().parse::<i32>().ok())
}

#[allow(dead_code)]
pub fn extract_quality(categories: &[String]) -> i32 {
    extract_quality_for_lang(categories, "", WikisourceLang::Ru)
}

pub fn extract_quality_for_lang(categories: &[String], html: &str, lang: WikisourceLang) -> i32 {
    let mut best = 0;
    for cat in categories {
        let name = cat
            .strip_prefix("Категория:")
            .or_else(|| cat.strip_prefix("Category:"))
            .unwrap_or(cat);
        let q = match name {
            "100%" | "Validated texts" | "Featured texts" => 100,
            "75%" | "Proofread texts" => 75,
            "50%" | "Text quality 50%" => 50,
            "25%" | "Not proofread" => 25,
            _ => 0,
        };
        if q > best {
            best = q;
        }
    }
    if lang == WikisourceLang::En && best < 100 {
        if html.contains("data-page-quality=\"4\"") {
            best = 100;
        } else if html.contains("data-page-quality=\"3\"") {
            best = best.max(75);
        } else if html.contains("data-page-quality=\"1\"") {
            best = best.max(25);
        }
    }
    best
}

fn extract_stanzas(dom: &VDom<'_>, parser: &Parser<'_>, title: &str) -> Vec<Vec<String>> {
    let norm_title = norm_cmp(title);
    let mut stanzas: Vec<Vec<String>> = Vec::new();

    for node in dom.nodes() {
        let Some(tag) = node.as_tag() else { continue };
        if !tag.name().as_utf8_str().eq_ignore_ascii_case("div") {
            continue;
        }
        if !has_class(tag, "poem") && !has_class(tag, "wst-poem") {
            continue;
        }
        if should_skip_tag(tag) {
            continue;
        }

        let mut builder = StanzaBuilder::new(&norm_title);
        walk_poem_children(tag, parser, &mut builder, false);
        builder.finish_into(&mut stanzas);
    }

    stanzas
}

fn count_en_non_poem_prose_chars(dom: &VDom<'_>, parser: &Parser<'_>) -> usize {
    let mut total = 0usize;
    for handle in dom.children() {
        if let Some(node) = handle.get(parser) {
            sum_en_prose_node(node, parser, &mut total);
        }
    }
    total
}

fn sum_en_prose_node(node: &Node<'_>, parser: &Parser<'_>, total: &mut usize) {
    let Some(tag) = node.as_tag() else { return };
    if should_skip_tag(tag)
        || has_class(tag, "poem")
        || has_class(tag, "wst-poem")
        || has_class(tag, "toc")
        || has_class(tag, "wst-toc")
    {
        return;
    }
    let raw_name = tag.name().as_utf8_str();
    let name = raw_name.trim_end_matches('/');
    if name.eq_ignore_ascii_case("p") {
        let txt = clean_inline_text(&collect_plain_text_from_tag(tag, parser));
        let len = txt.chars().count();
        if len >= 80 {
            *total += len;
        }
        return;
    }
    for child in tag.children().top().iter() {
        if let Some(child_node) = child.get(parser) {
            sum_en_prose_node(child_node, parser, total);
        }
    }
}

/// Strict fallback for English ProofreadPage poems formatted without `<div class="poem">`
/// (e.g. `wst-block-center` or `prp-pages-output` containing `<p>` blocks broken by `<br>`).
fn extract_en_proofread_fallback(
    dom: &VDom<'_>,
    parser: &Parser<'_>,
    title: &str,
) -> Vec<Vec<String>> {
    let norm_title = norm_cmp(title);

    for target_class in ["wst-block-center", "prp-pages-output"] {
        let mut stanzas: Vec<Vec<String>> = Vec::new();
        let mut total_br_breaks = 0usize;

        for node in dom.nodes() {
            let Some(tag) = node.as_tag() else { continue };
            if !tag.name().as_utf8_str().eq_ignore_ascii_case("div") {
                continue;
            }
            if !has_class(tag, target_class) || should_skip_tag(tag) {
                continue;
            }

            let mut builder = StanzaBuilder::new(&norm_title);
            walk_poem_children(tag, parser, &mut builder, true);
            total_br_breaks += builder.br_breaks;
            builder.finish_into(&mut stanzas);
        }

        if is_valid_fallback_verse(&stanzas, total_br_breaks) {
            return stanzas;
        }
    }

    Vec::new()
}

fn is_valid_fallback_verse(stanzas: &[Vec<String>], br_breaks: usize) -> bool {
    const IMPRINT_PHRASES: &[&str] = &[
        "this work is in the public domain",
        "retrieved from",
        "wikisource",
        "& co.",
        "ltd.",
        "published by",
        "printed by",
        "printed for",
        "price bound",
        "london & new york",
        "all rights reserved",
        "copyright",
        "enter'd at stationers",
        "entered at stationers",
        "bookseller",
    ];
    let mut lengths: Vec<usize> = Vec::new();
    let mut alpha_lines = 0usize;
    let mut upper_lines = 0usize;
    for stanza in stanzas {
        for line in stanza {
            let lower = line.to_lowercase();
            if IMPRINT_PHRASES.iter().any(|p| lower.contains(p)) {
                return false;
            }
            let len = line.chars().count();
            if len > 140 {
                return false;
            }
            let alpha_count = line.chars().filter(|c| c.is_ascii_alphabetic()).count();
            if alpha_count >= 3 {
                alpha_lines += 1;
                if line
                    .chars()
                    .filter(|c| c.is_ascii_alphabetic())
                    .all(|c| c.is_ascii_uppercase())
                {
                    upper_lines += 1;
                }
            }
            lengths.push(len);
        }
    }
    let total_lines = lengths.len();
    if total_lines < 4 {
        return false;
    }
    if alpha_lines > 0 && upper_lines.saturating_mul(2) > alpha_lines {
        return false;
    }
    // Require at least half of lines to come from explicit <br> breaks (rejects plain prose).
    if br_breaks.saturating_mul(2) < total_lines {
        return false;
    }
    lengths.sort_unstable();
    let median = lengths[total_lines / 2];
    median <= 90
}

struct StanzaBuilder<'a> {
    norm_title: &'a str,
    stanzas: Vec<Vec<String>>,
    current_stanza: Vec<String>,
    current_line: String,
    consecutive_br: usize,
    br_breaks: usize,
}

impl<'a> StanzaBuilder<'a> {
    fn new(norm_title: &'a str) -> Self {
        Self {
            norm_title,
            stanzas: Vec::new(),
            current_stanza: Vec::new(),
            current_line: String::new(),
            consecutive_br: 0,
            br_breaks: 0,
        }
    }

    fn push_gap(&mut self, tag: &HTMLTag<'_>) {
        if !self.current_line.trim().is_empty() {
            self.current_line.push(' ');
            return;
        }
        let mut spaces = 2usize;
        if let Some(style) = tag.attributes().get("style").flatten()
            && let Some(caps) = RE_GAP_EM.captures(&style.as_utf8_str())
            && let Ok(em) = caps[1].parse::<f64>()
        {
            spaces = (em.round() as usize).clamp(2, 8);
        }
        self.current_line.push_str(&" ".repeat(spaces));
    }

    fn push_text(&mut self, raw: &str) {
        let decoded = decode_html_entities(raw);
        let stripped = RE_STRIP_MARKER.replace_all(&decoded, "");
        let text = stripped.replace('\u{00A0}', " ").replace('\r', "");

        // If whitespace-only between consecutive <br> tags, do not reset counter.
        if text.trim().is_empty() && self.consecutive_br > 0 {
            if text.matches('\n').count() >= 2 {
                self.break_stanza();
            }
            return;
        }

        if !text.is_empty() {
            // Check blank-line stanza splits inside text nodes.
            let mut first = true;
            let lines: Vec<&str> = text.split('\n').collect();
            for chunk in &lines {
                if !first {
                    if chunk.trim().is_empty() {
                        self.break_stanza();
                        continue;
                    }
                    self.break_line();
                }
                first = false;
                if !chunk.trim().is_empty() {
                    self.consecutive_br = 0;
                }
                self.current_line.push_str(chunk);
            }
        }
    }

    fn push_br(&mut self) {
        self.br_breaks += 1;
        self.consecutive_br += 1;
        if self.consecutive_br >= 2 {
            self.break_stanza();
        } else {
            self.break_line();
        }
    }

    fn break_line(&mut self) {
        let trimmed = self.current_line.trim_end();
        if !trimmed.trim().is_empty() {
            let line = normalize_verse_line(trimmed);
            self.current_stanza.push(line);
        }
        self.current_line.clear();
    }

    fn break_stanza(&mut self) {
        self.break_line();
        if !self.current_stanza.is_empty() {
            self.stanzas.push(std::mem::take(&mut self.current_stanza));
        }
        self.consecutive_br = 0;
    }

    fn finish_into(mut self, out: &mut Vec<Vec<String>>) {
        self.break_stanza();
        out.extend(self.stanzas);
    }
}

fn normalize_verse_line(line: &str) -> String {
    // Preserve leading indentation (e.g. Mayakovsky or indented lines) while
    // collapsing runs of internal spaces created by inline markup removal.
    let leading_len = line.len() - line.trim_start().len();
    let trimmed = line.trim();
    let collapsed = RE_MULTI_SPACE.replace_all(trimmed, " ");
    if leading_len >= 2 {
        let indent = " ".repeat(leading_len.min(12));
        format!("{indent}{collapsed}")
    } else {
        collapsed.into_owned()
    }
}

fn walk_poem_children(
    tag: &HTMLTag<'_>,
    parser: &Parser<'_>,
    builder: &mut StanzaBuilder<'_>,
    skip_centered_headings: bool,
) {
    for child in tag.children().top().iter() {
        let Some(node) = child.get(parser) else {
            continue;
        };
        match node {
            Node::Raw(bytes) => {
                builder.push_text(&bytes.as_utf8_str());
            }
            Node::Comment(_) => {}
            Node::Tag(child_tag) => {
                if should_skip_tag(child_tag) {
                    continue;
                }
                let raw_tag_name = child_tag.name().as_utf8_str();
                let tag_name = raw_tag_name.trim_end_matches('/');
                if tag_name.eq_ignore_ascii_case("br") {
                    builder.push_br();
                    walk_poem_children(child_tag, parser, builder, skip_centered_headings);
                } else if tag_name.eq_ignore_ascii_case("span") && has_class(child_tag, "wst-gap") {
                    builder.push_gap(child_tag);
                } else if tag_name.eq_ignore_ascii_case("p") {
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder, skip_centered_headings);
                    builder.break_stanza();
                } else if tag_name.eq_ignore_ascii_case("div") {
                    if skip_centered_headings && has_class(child_tag, "wst-center") {
                        continue;
                    }
                    if has_class(child_tag, "title") {
                        let inner = collect_plain_text_from_tag(child_tag, parser);
                        if !builder.norm_title.is_empty() && norm_cmp(&inner) == builder.norm_title
                        {
                            continue;
                        }
                    }
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder, skip_centered_headings);
                    builder.break_stanza();
                } else if tag_name.eq_ignore_ascii_case("h1")
                    || tag_name.eq_ignore_ascii_case("h2")
                    || tag_name.eq_ignore_ascii_case("h3")
                    || tag_name.eq_ignore_ascii_case("h4")
                {
                    if skip_centered_headings {
                        continue;
                    }
                    let inner = collect_plain_text_from_tag(child_tag, parser);
                    if !builder.norm_title.is_empty() && norm_cmp(&inner) == builder.norm_title {
                        continue;
                    }
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder, skip_centered_headings);
                    builder.break_stanza();
                } else {
                    walk_poem_children(child_tag, parser, builder, skip_centered_headings);
                }
            }
        }
    }
}

fn should_skip_tag(tag: &HTMLTag<'_>) -> bool {
    let raw_name = tag.name().as_utf8_str();
    let name = raw_name.trim_end_matches('/');
    if name.eq_ignore_ascii_case("style")
        || name.eq_ignore_ascii_case("script")
        || name.eq_ignore_ascii_case("link")
        || name.eq_ignore_ascii_case("meta")
    {
        return true;
    }
    for skip in SKIP_CLASSES {
        if has_class(tag, skip) {
            return true;
        }
    }
    is_hidden_style(tag)
}

fn is_hidden_style(tag: &HTMLTag<'_>) -> bool {
    let Some(style) = tag.attributes().get("style").flatten() else {
        return false;
    };
    let compact: String = style
        .as_utf8_str()
        .to_lowercase()
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect();
    compact.contains("visibility:hidden") || compact.contains("display:none")
}

fn has_class(tag: &HTMLTag<'_>, class_name: &str) -> bool {
    let Some(attr) = tag.attributes().class() else {
        return false;
    };
    let s = attr.as_utf8_str();
    s.split_whitespace().any(|c| c == class_name)
}

fn find_first_anchor_text(tag: &HTMLTag<'_>, parser: &Parser<'_>) -> Option<String> {
    for child in tag.children().top().iter() {
        let Some(node) = child.get(parser) else {
            continue;
        };
        if let Some(child_tag) = node.as_tag() {
            if child_tag.name().as_utf8_str().eq_ignore_ascii_case("a") {
                let text = collect_plain_text_from_tag(child_tag, parser);
                if !text.trim().is_empty() {
                    return Some(text);
                }
            }
            if let Some(nested) = find_first_anchor_text(child_tag, parser) {
                return Some(nested);
            }
        }
    }
    None
}

fn collect_plain_text(node: &Node<'_>, parser: &Parser<'_>) -> String {
    match node {
        Node::Raw(bytes) => bytes.as_utf8_str().into_owned(),
        Node::Comment(_) => String::new(),
        Node::Tag(tag) => collect_plain_text_from_tag(tag, parser),
    }
}

fn collect_plain_text_from_tag(tag: &HTMLTag<'_>, parser: &Parser<'_>) -> String {
    let mut out = String::new();
    for child in tag.children().top().iter() {
        let Some(node) = child.get(parser) else {
            continue;
        };
        match node {
            Node::Raw(bytes) => out.push_str(&bytes.as_utf8_str()),
            Node::Comment(_) => {}
            Node::Tag(t) => {
                let raw_name = t.name().as_utf8_str();
                let name = raw_name.trim_end_matches('/');
                if name.eq_ignore_ascii_case("style") || name.eq_ignore_ascii_case("script") {
                    continue;
                }
                if name.eq_ignore_ascii_case("br") {
                    out.push(' ');
                    continue;
                }
                out.push_str(&collect_plain_text_from_tag(t, parser));
            }
        }
    }
    out
}

fn clean_inline_text(raw: &str) -> String {
    let decoded: Cow<'_, str> = decode_html_entities(raw);
    let stripped = RE_STRIP_MARKER.replace_all(&decoded, "");
    let replaced = stripped.replace(['\u{00A0}', '\r', '\n'], " ");
    RE_MULTI_SPACE
        .replace_all(replaced.trim(), " ")
        .trim()
        .to_string()
}

fn norm_cmp(s: &str) -> String {
    let lower = s.to_lowercase().replace('ё', "е");
    RE_NON_WORD.replace_all(&lower, "").into_owned()
}
