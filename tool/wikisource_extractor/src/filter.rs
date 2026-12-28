use std::collections::HashMap;
use std::sync::LazyLock;

use regex::Regex;

use crate::lang::WikisourceLang;
use crate::schema::{AuthorInfo, EnterpriseArticle, ParentPageInfo, ParsedPoem};

static RE_BORN_CAT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:Категория:)?Родившиеся в (\d{3,4}) году$").unwrap());
static RE_DIED_CAT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:Категория:)?Умершие в (\d{3,4}) году$").unwrap());
static RE_EN_BORN_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:Category:)?(?:\d{3,4} births|Authors born in (\d{3,4}))$").unwrap()
});
static RE_EN_DIED_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:Category:)?(?:\d{3,4} deaths|Authors died in (\d{3,4}))$").unwrap()
});
static RE_EN_AUTHOR_TITLE_DATES: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\(\s*(\d{3,4})\s*[—–\-]\s*(\d{3,4})\s*\)\s*$").unwrap());
static RE_TRAILING_PAREN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s*\([^)]*\)\s*$").unwrap());
static RE_LEADING_YEAR: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\b(\d{3,4})\b").unwrap());
static RE_PRE1918_HARD_SIGN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[а-яА-ЯёЁ]ъ(?:[\s.,;:!?»)—–\-]|$)").unwrap());
static RE_MULTI_SPACE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s+").unwrap());

static RE_EN_POETRY_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(?:poem|poems|poetry|sonnet|sonnets|ballad|ballads|elegy|elegies|ode|odes|epigram|epigrams|epic|epics|limerick|limericks|nursery rhymes?|hymn|hymns|lyric|lyrics|verse|verses|collections of poetry|poetry collections)\b",
    )
    .unwrap()
});
static RE_EN_DRAMA_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(?:plays|dramas?|tragedies|tragedy|comedies|comedy|masques?|operas?|librettos?|stage plays?|dramatic works?|closet dramas?|one-act plays?|verse plays?|histories \(plays\)|theatrical works?)\b",
    )
    .unwrap()
});
static RE_EN_OLD_MIDDLE_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(?:old english|middle english|anglo-saxon|early middle english|late middle english)\b",
    )
    .unwrap()
});
static RE_EN_NON_POETRY_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(?:novels?|short stor(?:y|ies)|essays?|biograph(?:y|ies)|autobiograph(?:y|ies)|correspondence|letters|speeches|sermons?|treatises?|dictionar(?:y|ies)|encyclopedias?|periodicals?|magazines?|newspapers?|statutes?|legislation|acts? of congress|supreme court|case law|proclamations?|memoirs?)\b",
    )
    .unwrap()
});
static RE_EN_TOC_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(?:table of contents|indices|index pages?|portals?|lists? of works|bibliograph(?:y|ies))\b",
    )
    .unwrap()
});
static RE_EN_PD_OLD_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^pd-old(?:-(?:7[05]|80|90|100|auto|assumed|expired)(?:-\d{4})?)?$").unwrap()
});
static RE_EN_US_ONLY_PD_CAT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^pd-(?:us(?:-\S*)?|old-(?:50|60)(?:-\S*)?|1923|1996|usgov(?:-\S*)?)$").unwrap()
});
static RE_EN_TRANSLATOR_PARAM: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\|\s*translator\s*=\s*([^\n|}]*)").unwrap());
static RE_EN_PLAY_TITLE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(?:/act\s+[ivxlcdm\d]+|/scene\s+[ivxlcdm\d]+|\(play\)$)").unwrap()
});
static RE_HTML_COMMENT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"<!--[\s\S]*?-->").unwrap());

#[derive(Debug, Clone)]
pub struct FilterConfig {
    pub lang: WikisourceLang,
    pub max_death_year: i32,
    pub max_undated_poem_year: i32,
    pub include_translations: bool,
}

impl Default for FilterConfig {
    fn default() -> Self {
        Self {
            lang: WikisourceLang::Ru,
            max_death_year: 1955,
            max_undated_poem_year: 1925,
            include_translations: false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RejectReason {
    NotRussianPoetry,
    NotPoetryParent,
    RevisionHub,
    Disambiguation,
    TableOfContents,
    Pre1918Category,
    Pre1918Title,
    Translation,
    DramaOrPlay,
    OldOrMiddleEnglish,
    ArchaicLongS,
    NoHtmlOrParseFailed,
    TooFewLines,
    LineTooLong,
    BodyTooLong,
    Pre1918Orthography,
    CopyrightedAuthor,
    UnknownDeathAfterCutoff,
    UnknownDeathNoYear,
}

impl RejectReason {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::NotRussianPoetry => "not_russian_poetry",
            Self::NotPoetryParent => "not_poetry_parent",
            Self::RevisionHub => "revision_hub",
            Self::Disambiguation => "disambiguation",
            Self::TableOfContents => "table_of_contents",
            Self::Pre1918Category => "pre_1918_category",
            Self::Pre1918Title => "pre_1918_title",
            Self::Translation => "translation",
            Self::DramaOrPlay => "drama_or_play",
            Self::OldOrMiddleEnglish => "old_or_middle_english",
            Self::ArchaicLongS => "archaic_long_s",
            Self::NoHtmlOrParseFailed => "no_html_or_parse_failed",
            Self::TooFewLines => "too_few_lines",
            Self::LineTooLong => "line_too_long",
            Self::BodyTooLong => "body_too_long",
            Self::Pre1918Orthography => "pre_1918_orthography",
            Self::CopyrightedAuthor => "copyrighted_author",
            Self::UnknownDeathAfterCutoff => "unknown_death_after_cutoff",
            Self::UnknownDeathNoYear => "unknown_death_no_year",
        }
    }
}

/// Result of page-level candidate classification before HTML parsing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CandidateKind {
    /// Page itself carries a poetry category.
    Direct,
    /// Subpage without its own poetry category; keep only if parent page is a poetry collection.
    NeedsParentCheck,
}

pub fn norm_author_key(name: &str) -> String {
    let lower = name.to_lowercase().replace('ё', "е");
    RE_MULTI_SPACE.replace_all(lower.trim(), " ").into_owned()
}

/// Strips a trailing parenthetical disambiguator (e.g. `" (1564-1616)"`)
/// from a normalized author key, returning `None` when none is present.
pub fn strip_author_disambiguator(norm_key: &str) -> Option<String> {
    let stripped = RE_TRAILING_PAREN.replace(norm_key, "");
    let trimmed = stripped.trim();
    if trimmed.is_empty() || trimmed == norm_key {
        None
    } else {
        Some(trimmed.to_string())
    }
}

pub fn norm_page_key(name: &str) -> String {
    RE_MULTI_SPACE
        .replace_all(name.trim().replace('_', " ").to_lowercase().trim(), " ")
        .into_owned()
}

/// Returns the parent prefix for a subpage (`"Book/Poem"` -> `"Book"`).
pub fn immediate_parent_page(page_name: &str) -> Option<&str> {
    page_name
        .rfind('/')
        .map(|idx| page_name[..idx].trim())
        .filter(|s| !s.is_empty())
}

/// Returns the root prefix for a subpage (`"Book/Part/Poem"` -> `"Book"`).
pub fn root_parent_page(page_name: &str) -> Option<&str> {
    page_name
        .find('/')
        .map(|idx| page_name[..idx].trim())
        .filter(|s| !s.is_empty())
}

/// Returns `(is_explicit_pd_old, has_us_only_pd)` derived from English Wikisource categories.
pub fn en_category_pd_flags(categories: &[String]) -> (bool, bool) {
    let mut is_pd_old = false;
    let mut is_us_only = false;
    for cat in categories {
        let bare = strip_en_category_prefix(cat).trim();
        if RE_EN_PD_OLD_CAT.is_match(bare) {
            is_pd_old = true;
        } else if RE_EN_US_ONLY_PD_CAT.is_match(bare) {
            is_us_only = true;
        }
    }
    (is_pd_old, is_us_only)
}

fn strip_en_category_prefix(cat: &str) -> &str {
    cat.strip_prefix("Category:")
        .or_else(|| cat.strip_prefix("category:"))
        .unwrap_or(cat)
}

/// Language-aware author-page metadata extraction.
pub fn extract_author_page_for_lang(
    article: &EnterpriseArticle,
    lang: WikisourceLang,
) -> Option<(String, AuthorInfo)> {
    match lang {
        WikisourceLang::Ru => extract_author_page_ru(article),
        WikisourceLang::En => extract_author_page_en(article),
    }
}

fn extract_author_page_ru(article: &EnterpriseArticle) -> Option<(String, AuthorInfo)> {
    let mut is_author = false;
    let mut born = None;
    let mut died = None;

    for cat in &article.categories {
        let name = cat.name.as_str();
        if name == "Категория:Все авторы" {
            is_author = true;
        }
        if born.is_none()
            && let Some(caps) = RE_BORN_CAT.captures(name)
        {
            born = caps[1].parse::<i32>().ok();
        }
        if died.is_none()
            && let Some(caps) = RE_DIED_CAT.captures(name)
        {
            died = caps[1].parse::<i32>().ok();
            is_author = true;
        }
    }

    if !is_author {
        is_author = article
            .templates
            .iter()
            .any(|t| t.name == "Шаблон:Обавторе");
    }

    if !is_author {
        return None;
    }

    let wikidata_id = article
        .main_entity
        .as_ref()
        .and_then(|e| e.identifier.clone())
        .filter(|id| !id.is_empty());

    let key = norm_author_key(&article.name);
    if key.is_empty() {
        return None;
    }

    Some((
        key,
        AuthorInfo {
            born,
            died,
            wikidata_id,
        },
    ))
}

fn extract_author_page_en(article: &EnterpriseArticle) -> Option<(String, AuthorInfo)> {
    let is_author_ns = article.name.starts_with("Author:");
    if article.templates.iter().any(|t| {
        let bare = t
            .name
            .strip_prefix("Template:")
            .or_else(|| t.name.strip_prefix("template:"))
            .unwrap_or(&t.name);
        let lower = bare.to_lowercase();
        lower == "disambiguation" || lower == "disambig"
    }) {
        return None;
    }

    let mut born = None;
    let mut died = None;
    let mut has_author_cat = is_author_ns;

    for cat in &article.categories {
        let name = cat.name.as_str();
        let bare_lower = strip_en_category_prefix(name).to_lowercase();
        if is_en_disambig_category(&bare_lower) {
            return None;
        }
        if born.is_none() && RE_EN_BORN_CAT.is_match(name) {
            born = RE_LEADING_YEAR
                .find(strip_en_category_prefix(name))
                .and_then(|m| m.as_str().parse::<i32>().ok());
            has_author_cat = true;
        }
        if died.is_none() && RE_EN_DIED_CAT.is_match(name) {
            died = RE_LEADING_YEAR
                .find(strip_en_category_prefix(name))
                .and_then(|m| m.as_str().parse::<i32>().ok());
            has_author_cat = true;
        }
    }

    if !has_author_cat {
        return None;
    }

    let clean_name = article
        .name
        .strip_prefix("Author:")
        .unwrap_or(&article.name);
    if (born.is_none() || died.is_none())
        && let Some(caps) = RE_EN_AUTHOR_TITLE_DATES.captures(clean_name)
    {
        if born.is_none() {
            born = caps[1].parse::<i32>().ok();
        }
        if died.is_none() {
            died = caps[2].parse::<i32>().ok();
        }
    }
    let key = norm_author_key(clean_name);
    if key.is_empty() {
        return None;
    }

    let wikidata_id = article
        .main_entity
        .as_ref()
        .and_then(|e| e.identifier.clone())
        .filter(|id| !id.is_empty());

    Some((
        key,
        AuthorInfo {
            born,
            died,
            wikidata_id,
        },
    ))
}

/// Checks category- and title-level filters before running HTML parsing.
#[allow(dead_code)]
pub fn check_poem_candidate(
    article: &EnterpriseArticle,
    cfg: &FilterConfig,
) -> Result<(), RejectReason> {
    classify_poem_candidate(article, cfg).map(|_| ())
}

/// Classifies an article as a direct poetry candidate, a deferred subpage candidate,
/// or a rejected article.
pub fn classify_poem_candidate(
    article: &EnterpriseArticle,
    cfg: &FilterConfig,
) -> Result<CandidateKind, RejectReason> {
    match cfg.lang {
        WikisourceLang::Ru => check_poem_candidate_ru(article, cfg).map(|()| CandidateKind::Direct),
        WikisourceLang::En => classify_poem_candidate_en(article, cfg),
    }
}

fn check_poem_candidate_ru(
    article: &EnterpriseArticle,
    cfg: &FilterConfig,
) -> Result<(), RejectReason> {
    let mut is_ru_poetry = false;
    for cat in &article.categories {
        let name = cat.name.as_str();
        if name == "Категория:Русская поэзия" {
            is_ru_poetry = true;
        } else if name == "Категория:Списки редакций" {
            return Err(RejectReason::RevisionHub);
        } else if name == "Категория:Неоднозначность" {
            return Err(RejectReason::Disambiguation);
        } else if name == "Категория:Оглавления" {
            return Err(RejectReason::TableOfContents);
        }
        let lower = name.to_lowercase();
        if lower.contains("дореформенной орфографии") {
            return Err(RejectReason::Pre1918Category);
        }
        if !cfg.include_translations && lower.contains("перевод") {
            return Err(RejectReason::Translation);
        }
    }

    if !is_ru_poetry {
        return Err(RejectReason::NotRussianPoetry);
    }

    let page_name = article.name.as_str();
    if is_pre_1918_title(page_name) {
        return Err(RejectReason::Pre1918Title);
    }

    if !cfg.include_translations && article.templates.iter().any(|t| t.name == "Шаблон:Перевод")
    {
        return Err(RejectReason::Translation);
    }

    Ok(())
}

/// Checks if English header wikitext explicitly specifies a non-empty `translator` parameter.
pub fn has_en_translator_in_wikitext(wikitext: &str) -> bool {
    let Some(caps) = RE_EN_TRANSLATOR_PARAM.captures(wikitext) else {
        return false;
    };
    let raw = RE_HTML_COMMENT.replace_all(&caps[1], "");
    let trimmed = raw.trim().trim_matches(|c: char| c == '[' || c == ']');
    if trimmed.is_empty() {
        return false;
    }
    let lower = trimmed.to_lowercase();
    !matches!(lower.as_str(), "none" | "n/a" | "no" | "—" | "–" | "-")
}

fn is_en_translation_category(bare_cat_lower: &str) -> bool {
    bare_cat_lower.contains("translation")
        || bare_cat_lower.contains("translated from")
        || bare_cat_lower.contains("works translated")
}

fn is_en_disambig_category(bare_cat_lower: &str) -> bool {
    bare_cat_lower == "mainspace disambiguation pages"
        || bare_cat_lower == "disambiguation pages"
        || bare_cat_lower.contains("disambiguation")
}

fn is_en_versions_category(bare_cat_lower: &str) -> bool {
    bare_cat_lower == "versions pages" || bare_cat_lower.ends_with(" versions pages")
}

fn is_en_rejected_template(name: &str, include_translations: bool) -> Option<RejectReason> {
    let bare = name
        .strip_prefix("Template:")
        .or_else(|| name.strip_prefix("template:"))
        .unwrap_or(name);
    let lower = bare.replace('_', " ").to_lowercase();
    if lower == "disambiguation" || lower == "disambig" {
        return Some(RejectReason::Disambiguation);
    }
    if (lower == "versions" || lower.ends_with("versions")) && !lower.contains("other versions") {
        return Some(RejectReason::RevisionHub);
    }
    if !include_translations && (lower == "translation" || lower == "translated") {
        return Some(RejectReason::Translation);
    }
    None
}

pub fn check_en_hard_reject(
    article: &EnterpriseArticle,
    include_translations: bool,
) -> Option<RejectReason> {
    if RE_EN_PLAY_TITLE.is_match(&article.name) {
        return Some(RejectReason::DramaOrPlay);
    }
    for tmpl in &article.templates {
        if let Some(reason) = is_en_rejected_template(&tmpl.name, include_translations) {
            return Some(reason);
        }
    }
    for cat in &article.categories {
        let bare = strip_en_category_prefix(&cat.name);
        let lower = bare.to_lowercase();
        if is_en_disambig_category(&lower) {
            return Some(RejectReason::Disambiguation);
        }
        if is_en_versions_category(&lower) {
            return Some(RejectReason::RevisionHub);
        }
        if RE_EN_TOC_CAT.is_match(bare) {
            return Some(RejectReason::TableOfContents);
        }
        if RE_EN_OLD_MIDDLE_CAT.is_match(bare) {
            return Some(RejectReason::OldOrMiddleEnglish);
        }
        if RE_EN_DRAMA_CAT.is_match(bare) {
            return Some(RejectReason::DramaOrPlay);
        }
        if !include_translations && is_en_translation_category(&lower) {
            return Some(RejectReason::Translation);
        }
    }
    if !include_translations
        && let Some(wt) = article
            .article_body
            .as_ref()
            .and_then(|b| b.wikitext.as_deref())
        && has_en_translator_in_wikitext(wt)
    {
        return Some(RejectReason::Translation);
    }
    None
}

pub fn has_en_poetry_category(categories: &[String]) -> bool {
    let mut matched = false;
    let mut non_poetry = false;
    for cat in categories {
        let bare = strip_en_category_prefix(cat);
        if RE_EN_POETRY_CAT.is_match(bare) {
            matched = true;
        }
        if RE_EN_NON_POETRY_CAT.is_match(bare) {
            non_poetry = true;
        }
    }
    // Allow poetry books even if a broad category mentions essays unless no poetry cat exists.
    if matched {
        return true;
    }
    let _ = non_poetry;
    false
}

pub fn is_en_editorial_subpage(page_name: &str) -> bool {
    if !page_name.contains('/') {
        return false;
    }
    let last = page_name.rsplit('/').next().unwrap_or(page_name);
    let no_paren = RE_TRAILING_PAREN.replace(last, "");
    let normalized = RE_MULTI_SPACE
        .replace_all(no_paren.trim(), " ")
        .to_lowercase()
        .replace('’', "'");
    matches!(
        normalized.as_str(),
        "notes"
            | "note"
            | "endnotes"
            | "footnotes"
            | "editorial notes"
            | "textual notes"
            | "explanatory notes"
            | "critical notes"
            | "biographical note"
            | "biographical notes"
            | "publisher's note"
            | "editor's note"
            | "author's note"
            | "index"
            | "indices"
            | "general index"
            | "index of first lines"
            | "index of titles"
            | "index of authors"
            | "index of poems"
            | "glossary"
            | "vocabulary"
            | "errata"
            | "corrigenda"
            | "addenda"
            | "appendix"
            | "appendices"
            | "bibliography"
            | "chronology"
            | "abbreviations"
            | "commentary"
            | "contents"
            | "table of contents"
            | "title page"
            | "half-title"
            | "half title"
            | "frontispiece"
            | "front matter"
            | "back matter"
            | "colophon"
            | "imprint"
            | "copyright"
            | "cover"
            | "list of illustrations"
            | "illustrations"
            | "text"
            | "the text"
    )
}

fn classify_poem_candidate_en(
    article: &EnterpriseArticle,
    cfg: &FilterConfig,
) -> Result<CandidateKind, RejectReason> {
    if is_en_editorial_subpage(&article.name) {
        return Err(RejectReason::TableOfContents);
    }
    if let Some(reason) = check_en_hard_reject(article, cfg.include_translations) {
        return Err(reason);
    }

    let mut is_poetry = false;
    let mut is_prose = false;
    for cat in &article.categories {
        let bare = strip_en_category_prefix(&cat.name);
        if RE_EN_POETRY_CAT.is_match(bare) {
            is_poetry = true;
        }
        if RE_EN_NON_POETRY_CAT.is_match(bare) {
            is_prose = true;
        }
    }

    if is_poetry {
        return Ok(CandidateKind::Direct);
    }
    if is_prose {
        return Err(RejectReason::NotRussianPoetry);
    }
    if article.name.contains('/') {
        return Ok(CandidateKind::NeedsParentCheck);
    }
    Err(RejectReason::NotRussianPoetry)
}

/// Builds a `ParentPageInfo` entry for an English collection/book page.
///
/// Only stores entries that carry useful metadata (poetry status, rejection flag,
/// year, PD flags, or author) to keep memory compact across millions of records.
pub fn build_parent_page_info_en(
    article: &EnterpriseArticle,
    cats: &[String],
    include_translations: bool,
    author_name: Option<String>,
    inline_born: Option<i32>,
    inline_died: Option<i32>,
    year: Option<i32>,
) -> Option<(String, ParentPageInfo)> {
    let key = norm_page_key(&article.name);
    if key.is_empty() {
        return None;
    }

    let is_rejected_parent = check_en_hard_reject(article, include_translations).is_some();
    let is_poetry_collection = !is_rejected_parent && has_en_poetry_category(cats);
    let (is_explicit_pd_old, has_us_only_pd) = en_category_pd_flags(cats);

    let useful = is_poetry_collection
        || is_rejected_parent
        || is_explicit_pd_old
        || has_us_only_pd
        || author_name.is_some()
        || inline_died.is_some()
        || year.is_some();
    if !useful {
        return None;
    }

    Some((
        key,
        ParentPageInfo {
            is_poetry_collection,
            is_rejected_parent,
            author_name,
            inline_born,
            inline_died,
            year,
            is_explicit_pd_old,
            has_us_only_pd,
        },
    ))
}

pub fn is_pre_1918_title(name: &str) -> bool {
    name.ends_with("/ДО") || name.contains("(ДО)") || name.contains("/ДО)")
}

/// Returns `true` for categories worth preserving in a compact poetry slice.
pub fn is_poetry_slice_category(cat_name: &str, lang: WikisourceLang) -> bool {
    match lang {
        WikisourceLang::Ru => {
            if cat_name == "Категория:Русская поэзия" {
                return true;
            }
            let lower = cat_name.to_lowercase();
            lower.contains("поэзи")
                || lower.contains("стихотворени")
                || lower.contains("поэмы")
                || lower.contains("басни")
                || lower.contains("баллад")
        }
        WikisourceLang::En => RE_EN_POETRY_CAT.is_match(strip_en_category_prefix(cat_name)),
    }
}

/// Validates extracted verse body length, line length, and orthography for Russian.
#[allow(dead_code)]
pub fn check_body(body: &str, line_count: usize) -> Result<(), RejectReason> {
    check_body_for_lang(body, line_count, WikisourceLang::Ru)
}

/// Validates extracted verse body length, line length, and language-specific orthography.
pub fn check_body_for_lang(
    body: &str,
    line_count: usize,
    lang: WikisourceLang,
) -> Result<(), RejectReason> {
    if line_count < 2 {
        return Err(RejectReason::TooFewLines);
    }
    if body.chars().count() > 250_000 {
        return Err(RejectReason::BodyTooLong);
    }
    for line in body.lines() {
        if line.chars().count() > 220 {
            return Err(RejectReason::LineTooLong);
        }
    }
    match lang {
        WikisourceLang::Ru => {
            if is_pre_1918_text(body) {
                return Err(RejectReason::Pre1918Orthography);
            }
        }
        WikisourceLang::En => {
            if has_old_or_middle_english_chars(body) {
                return Err(RejectReason::OldOrMiddleEnglish);
            }
            if line_count <= 8 && is_en_imprint_body(body) {
                return Err(RejectReason::TooFewLines);
            }
        }
    }
    Ok(())
}

pub fn is_en_imprint_body(body: &str) -> bool {
    let lower = body.to_lowercase();
    const IMPRINT_PHRASES: &[&str] = &[
        "& co.",
        "ltd.",
        "published by",
        "printed by",
        "printed for",
        "price bound",
        "london & new york",
        "all rights reserved",
        "enter'd at stationers",
        "entered at stationers",
        "bookseller",
    ];
    IMPRINT_PHRASES.iter().any(|p| lower.contains(p))
}

pub fn has_old_or_middle_english_chars(body: &str) -> bool {
    body.chars()
        .any(|c| matches!(c, 'þ' | 'Þ' | 'ð' | 'Ð' | 'ȝ' | 'Ȝ' | 'ƿ' | 'Ƿ'))
}

pub fn is_pre_1918_text(body: &str) -> bool {
    if body
        .chars()
        .any(|c| matches!(c, 'ѣ' | 'Ѣ' | 'ѳ' | 'Ѳ' | 'ѵ' | 'Ѵ'))
    {
        return true;
    }
    RE_PRE1918_HARD_SIGN.find_iter(body).count() >= 2
}

/// Returns `true` when [name] is empty or represents an anonymous/unknown author.
pub fn is_anonymous_author(name: &str) -> bool {
    let key = norm_author_key(name);
    key.is_empty()
        || matches!(
            key.as_str(),
            "anonymous"
                | "[anonymous]"
                | "unknown"
                | "unknown author"
                | "various"
                | "various authors"
                | "неизвестный автор"
                | "неизвестен"
                | "народная"
                | "без автора"
        )
}

/// Returns `true` when [year] is plausible for an author with the given lifespan.
///
/// Corrupted lifespans where `born > died` are ignored rather than falsely rejecting
/// valid dates. Works dated before `born + 5` or after `died` are rejected as
/// likely edition/publication or mis-inherited dates.
pub fn is_plausible_poem_year(year: i32, born: Option<i32>, died: Option<i32>) -> bool {
    if let (Some(b), Some(d)) = (born, died)
        && b > d
    {
        return true;
    }
    if died.is_some_and(|d| year > d) {
        return false;
    }
    if born.is_some_and(|b| year < b + 5) {
        return false;
    }
    true
}

/// Clears `poem.year_created` when it falls outside a known non-anonymous author's lifespan.
pub fn sanitize_poem_year(poem: &mut ParsedPoem) {
    if is_anonymous_author(&poem.author_name) {
        return;
    }
    if let Some(y) = poem.year_created
        && !is_plausible_poem_year(y, poem.resolved_born, poem.resolved_died)
    {
        poem.year_created = None;
    }
}

/// Resolves author metadata from the author index and enforces the strict global PD gate.
pub fn apply_pd_gate(
    poem: &mut ParsedPoem,
    authors: &HashMap<String, AuthorInfo>,
    cfg: &FilterConfig,
) -> Result<(), RejectReason> {
    if is_anonymous_author(&poem.author_name) {
        poem.resolved_born = None;
        poem.resolved_died = None;
    } else {
        let key = norm_author_key(&poem.author_name);
        if let Some(info) = authors.get(&key) {
            poem.resolved_born = info.born.or(poem.inline_born);
            poem.resolved_died = info.died.or(poem.inline_died);
            if poem.wikidata_id.is_none() {
                poem.wikidata_id = info.wikidata_id.clone();
            }
        } else {
            poem.resolved_born = poem.inline_born;
            poem.resolved_died = poem.inline_died;
        }
    }

    match poem.resolved_died {
        Some(died) if died <= cfg.max_death_year => {
            sanitize_poem_year(poem);
            Ok(())
        }
        Some(_) => Err(RejectReason::CopyrightedAuthor),
        None => {
            // For English Wikisource, explicit global PD-old* categories (excluding US-only PD)
            // allow undated works when the author's death year is unavailable offline.
            if cfg.lang == WikisourceLang::En && poem.is_explicit_pd_old {
                sanitize_poem_year(poem);
                return Ok(());
            }
            match poem.pd_year.or(poem.year_created) {
                Some(year) if year <= cfg.max_undated_poem_year => {
                    sanitize_poem_year(poem);
                    Ok(())
                }
                Some(_) => Err(RejectReason::UnknownDeathAfterCutoff),
                None => Err(RejectReason::UnknownDeathNoYear),
            }
        }
    }
}
