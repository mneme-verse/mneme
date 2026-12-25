use std::borrow::Cow;
use std::sync::LazyLock;

use html_escape::decode_html_entities;
use regex::Regex;
use tl::{HTMLTag, Node, Parser, ParserOptions, VDom};

static RE_YEAR: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\b(1[6-9]\d{2}|20\d{2})\b").unwrap());
static RE_CAT_YEAR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:Категория:)?(?:Поэзия|Литература|Стихотворения)\s+(\d{4})\s+года$").unwrap()
});
static RE_AUTHOR_PREFIX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^автор[:\s]+").unwrap());
static RE_TRAILING_AUTHOR_PAREN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s*\([^)]*\)\s*$").unwrap());
static RE_WIKI_AUTHOR_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)\|\s*АВТОР\s*=\s*([^\n|]+)").unwrap());
static RE_WIKI_DATE_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)\|\s*ДАТАСОЗДАНИЯ\s*=\s*([^\n|]+)").unwrap());
static RE_WIKI_LINK: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\[\[(?:[^|\]]*\|)?([^\]]+)\]\]").unwrap());
static RE_LIFE_DATES: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\(\s*(\d{3,4})\s*[—–\-]\s*(\d{3,4})\s*\)").unwrap());
static RE_SINGLE_DIED: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(?:ум\.|†)\s*(\d{3,4})").unwrap());
static RE_MULTI_SPACE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[ \t]+").unwrap());
static RE_NON_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^а-яa-z0-9]+").unwrap());
static RE_BR_TAG: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)<br(?:\s[^>]*)?/?>").unwrap());
static RE_STRIP_MARKER: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"\x7f?'"`UNIQ--[a-zA-Z0-9_-]+-QINU`"'\x7f?"#).unwrap());

const SKIP_CLASSES: &[&str] = &[
    "ws-noexport",
    "pagenumber",
    "pagenum",
    "linenum",
    "mw-editsection",
    "reference",
    "noprint",
    "mw-empty-elt",
    "poem-title",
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

/// Metadata and stanzas extracted from a single Parsoid HTML article.
#[derive(Debug, Clone, Default)]
pub struct ExtractedHtml {
    pub title: String,
    pub author_name: String,
    pub inline_born: Option<i32>,
    pub inline_died: Option<i32>,
    pub year_created: Option<i32>,
    pub quality: i32,
    pub stanzas: Vec<Vec<String>>,
}

pub fn extract_from_article(
    page_name: &str,
    html: &str,
    wikitext: Option<&str>,
    categories: &[String],
) -> Option<ExtractedHtml> {
    let stripped = strip_parsoid_data_attrs(html);
    let normalized = normalize_br_tags(&stripped);
    let dom = tl::parse(&normalized, ParserOptions::default()).ok()?;
    let parser = dom.parser();

    let title = extract_title(&dom, parser, page_name);
    let (mut author_name, mut inline_born, mut inline_died) = extract_author(&dom, parser);

    if let Some(wt) = wikitext {
        let (wt_author, wt_born, wt_died) = extract_author_from_wikitext(wt);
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

    if title.is_empty() || author_name.is_empty() {
        return None;
    }

    let year_created = extract_year(&dom, parser, wikitext, categories);
    let quality = extract_quality(categories);
    let stanzas = extract_stanzas(&dom, parser, &title);

    Some(ExtractedHtml {
        title,
        author_name,
        inline_born,
        inline_died,
        year_created,
        quality,
        stanzas,
    })
}

fn extract_title(dom: &VDom<'_>, parser: &Parser<'_>, page_name: &str) -> String {
    for id in ["ws-title", "header_title_text"] {
        if let Some(handle) = dom.get_element_by_id(id)
            && let Some(node) = handle.get(parser)
        {
            let text = clean_inline_text(&collect_plain_text(node, parser));
            if !text.is_empty()
                && text.chars().count() <= 180
                && !text.contains("автор ")
                && !text.contains("Дата создания:")
            {
                return text;
            }
        }
    }
    clean_page_name_as_title(page_name)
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
            // Prefer the inner link text (avoids "автор " prefix label and life dates).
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

fn extract_author_from_wikitext(wt: &str) -> (Option<String>, Option<i32>, Option<i32>) {
    let Some(caps) = RE_WIKI_AUTHOR_PARAM.captures(wt) else {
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
    if let Some(caps) = RE_SINGLE_DIED.captures(text) {
        return (None, caps[1].parse::<i32>().ok());
    }
    (None, None)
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
) -> Option<i32> {
    for id in ["ws-created", "ws-published"] {
        if let Some(handle) = dom.get_element_by_id(id)
            && let Some(node) = handle.get(parser)
        {
            let txt = collect_plain_text(node, parser);
            if let Some(y) = find_year(&txt) {
                return Some(y);
            }
        }
    }
    for cat in categories {
        if let Some(caps) = RE_CAT_YEAR.captures(cat)
            && let Ok(y) = caps[1].parse::<i32>()
        {
            return Some(y);
        }
    }
    if let Some(wt) = wikitext
        && let Some(caps) = RE_WIKI_DATE_PARAM.captures(wt)
        && let Some(y) = find_year(&caps[1])
    {
        return Some(y);
    }
    None
}

fn find_year(text: &str) -> Option<i32> {
    RE_YEAR
        .find(text)
        .and_then(|m| m.as_str().parse::<i32>().ok())
}

pub fn extract_quality(categories: &[String]) -> i32 {
    let mut best = 0;
    for cat in categories {
        let name = cat.strip_prefix("Категория:").unwrap_or(cat);
        let q = match name {
            "100%" => 100,
            "75%" => 75,
            "50%" => 50,
            "25%" => 25,
            _ => 0,
        };
        if q > best {
            best = q;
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
        if !has_class(tag, "poem") {
            continue;
        }
        if should_skip_tag(tag) {
            continue;
        }

        let mut builder = StanzaBuilder::new(&norm_title);
        walk_poem_children(tag, parser, &mut builder);
        builder.finish_into(&mut stanzas);
    }

    stanzas
}

struct StanzaBuilder<'a> {
    norm_title: &'a str,
    stanzas: Vec<Vec<String>>,
    current_stanza: Vec<String>,
    current_line: String,
    consecutive_br: usize,
}

impl<'a> StanzaBuilder<'a> {
    fn new(norm_title: &'a str) -> Self {
        Self {
            norm_title,
            stanzas: Vec::new(),
            current_stanza: Vec::new(),
            current_line: String::new(),
            consecutive_br: 0,
        }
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

fn walk_poem_children(tag: &HTMLTag<'_>, parser: &Parser<'_>, builder: &mut StanzaBuilder<'_>) {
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
                    walk_poem_children(child_tag, parser, builder);
                } else if tag_name.eq_ignore_ascii_case("p") {
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder);
                    builder.break_stanza();
                } else if tag_name.eq_ignore_ascii_case("div") {
                    if has_class(child_tag, "title") {
                        let inner = collect_plain_text_from_tag(child_tag, parser);
                        if !builder.norm_title.is_empty() && norm_cmp(&inner) == builder.norm_title
                        {
                            continue;
                        }
                    }
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder);
                    builder.break_stanza();
                } else if tag_name.eq_ignore_ascii_case("h1")
                    || tag_name.eq_ignore_ascii_case("h2")
                    || tag_name.eq_ignore_ascii_case("h3")
                    || tag_name.eq_ignore_ascii_case("h4")
                {
                    let inner = collect_plain_text_from_tag(child_tag, parser);
                    if !builder.norm_title.is_empty() && norm_cmp(&inner) == builder.norm_title {
                        continue;
                    }
                    builder.break_stanza();
                    walk_poem_children(child_tag, parser, builder);
                    builder.break_stanza();
                } else {
                    walk_poem_children(child_tag, parser, builder);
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
