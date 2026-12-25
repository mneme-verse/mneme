use std::collections::HashMap;
use std::sync::LazyLock;

use regex::Regex;

use crate::schema::{AuthorInfo, EnterpriseArticle, ParsedPoem};

static RE_BORN_CAT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:Категория:)?Родившиеся в (\d{3,4}) году$").unwrap());
static RE_DIED_CAT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:Категория:)?Умершие в (\d{3,4}) году$").unwrap());
static RE_PRE1918_HARD_SIGN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[а-яА-ЯёЁ]ъ(?:[\s.,;:!?»)—–\-]|$)").unwrap());
static RE_MULTI_SPACE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s+").unwrap());

#[derive(Debug, Clone)]
pub struct FilterConfig {
    pub max_death_year: i32,
    pub max_undated_poem_year: i32,
    pub include_translations: bool,
}

impl Default for FilterConfig {
    fn default() -> Self {
        Self {
            max_death_year: 1955,
            max_undated_poem_year: 1925,
            include_translations: false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RejectReason {
    NotRussianPoetry,
    RevisionHub,
    Disambiguation,
    TableOfContents,
    Pre1918Category,
    Pre1918Title,
    Translation,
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
            Self::RevisionHub => "revision_hub",
            Self::Disambiguation => "disambiguation",
            Self::TableOfContents => "table_of_contents",
            Self::Pre1918Category => "pre_1918_category",
            Self::Pre1918Title => "pre_1918_title",
            Self::Translation => "translation",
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

pub fn norm_author_key(name: &str) -> String {
    let lower = name.to_lowercase().replace('ё', "е");
    RE_MULTI_SPACE.replace_all(lower.trim(), " ").into_owned()
}

/// Returns `(norm_author_key, AuthorInfo)` if the article looks like an author page.
pub fn extract_author_page(article: &EnterpriseArticle) -> Option<(String, AuthorInfo)> {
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

/// Checks category- and title-level filters before running HTML parsing.
pub fn check_poem_candidate(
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

pub fn is_pre_1918_title(name: &str) -> bool {
    name.ends_with("/ДО") || name.contains("(ДО)") || name.contains("/ДО)")
}

/// Returns `true` for categories worth preserving in a compact poetry slice.
pub fn is_poetry_slice_category(cat_name: &str) -> bool {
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

/// Validates extracted verse body length, line length, and modern orthography.
pub fn check_body(body: &str, line_count: usize) -> Result<(), RejectReason> {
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
    if is_pre_1918_text(body) {
        return Err(RejectReason::Pre1918Orthography);
    }
    Ok(())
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

/// Resolves author metadata from the author index and enforces the PD gate.
pub fn apply_pd_gate(
    poem: &mut ParsedPoem,
    authors: &HashMap<String, AuthorInfo>,
    cfg: &FilterConfig,
) -> Result<(), RejectReason> {
    let key = norm_author_key(&poem.author_name);
    if let Some(info) = authors.get(&key) {
        poem.resolved_born = info.born.or(poem.inline_born);
        poem.resolved_died = info.died.or(poem.inline_died);
        poem.wikidata_id = info.wikidata_id.clone();
    } else {
        poem.resolved_born = poem.inline_born;
        poem.resolved_died = poem.inline_died;
    }

    match poem.resolved_died {
        Some(died) if died <= cfg.max_death_year => Ok(()),
        Some(_) => Err(RejectReason::CopyrightedAuthor),
        None => match poem.year_created {
            Some(year) if year <= cfg.max_undated_poem_year => Ok(()),
            Some(_) => Err(RejectReason::UnknownDeathAfterCutoff),
            None => Err(RejectReason::UnknownDeathNoYear),
        },
    }
}
