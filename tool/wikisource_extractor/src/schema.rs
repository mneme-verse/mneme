use serde::{Deserialize, Serialize};

/// Subset of a Wikimedia Enterprise HTML NDJSON record.
#[derive(Debug, Clone, Deserialize)]
pub struct EnterpriseArticle {
    #[serde(default)]
    pub name: String,
    pub identifier: i64,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub main_entity: Option<EntityRef>,
    #[serde(default)]
    pub categories: Vec<NamedRef>,
    #[serde(default)]
    pub templates: Vec<NamedRef>,
    #[serde(default)]
    pub article_body: Option<ArticleBody>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct EntityRef {
    #[serde(default)]
    pub identifier: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct NamedRef {
    #[serde(default)]
    pub name: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ArticleBody {
    #[serde(default)]
    pub html: Option<String>,
    #[serde(default)]
    pub wikitext: Option<String>,
}

/// PoeTree-compatible JSON output consumed by `tool/builder.dart`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PoeTreeOutput {
    pub id: String,
    pub source_corpus: String,
    pub title: String,
    pub author: Vec<PoeTreeAuthor>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year_created: Option<i32>,
    #[serde(skip_serializing_if = "Vec::is_empty", default)]
    pub alt_titles: Vec<String>,
    pub body: Vec<PoeTreeLine>,
    pub source: PoeTreeSource,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PoeTreeAuthor {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub born: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub died: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub wiki: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PoeTreeLine {
    pub text: String,
    pub stanza_id: i32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PoeTreeSource {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    pub license: String,
}

/// Metadata extracted from a Wikisource author page or PoeTree author record.
#[derive(Debug, Clone, Default)]
pub struct AuthorInfo {
    pub born: Option<i32>,
    pub died: Option<i32>,
    pub wikidata_id: Option<String>,
}

/// Metadata extracted from a parent collection/book page (used for English subpages).
#[derive(Debug, Clone, Default)]
pub struct ParentPageInfo {
    pub is_poetry_collection: bool,
    pub is_rejected_parent: bool,
    pub author_name: Option<String>,
    pub inline_born: Option<i32>,
    pub inline_died: Option<i32>,
    pub year: Option<i32>,
    pub is_explicit_pd_old: bool,
    pub has_us_only_pd: bool,
}

/// Intermediate parsed poem before cross-edition and cross-corpus dedup.
#[derive(Debug, Clone)]
pub struct ParsedPoem {
    pub identifier: i64,
    pub page_name: String,
    pub url: Option<String>,
    pub title: String,
    pub author_name: String,
    pub inline_born: Option<i32>,
    pub inline_died: Option<i32>,
    pub resolved_born: Option<i32>,
    pub resolved_died: Option<i32>,
    pub wikidata_id: Option<String>,
    pub year_created: Option<i32>,
    pub pd_year: Option<i32>,
    pub quality: i32,
    pub stanzas: Vec<Vec<String>>,
    pub has_yo_tag: bool,
    pub alt_titles: Vec<String>,
    pub is_explicit_pd_old: bool,
    pub has_us_only_pd: bool,
    pub has_long_s: bool,
    pub needs_parent_poetry_check: bool,
}

impl ParsedPoem {
    pub fn body_text(&self) -> String {
        self.stanzas
            .iter()
            .map(|stanza| stanza.join("\n"))
            .collect::<Vec<_>>()
            .join("\n\n")
    }

    pub fn line_count(&self) -> usize {
        self.stanzas.iter().map(Vec::len).sum()
    }

    pub fn into_output(self) -> PoeTreeOutput {
        let mut body = Vec::with_capacity(self.line_count());
        for (stanza_idx, stanza) in self.stanzas.into_iter().enumerate() {
            let stanza_id = (stanza_idx as i32) + 1;
            for line in stanza {
                body.push(PoeTreeLine {
                    text: line,
                    stanza_id,
                });
            }
        }
        PoeTreeOutput {
            id: format!("ws-{}", self.identifier),
            source_corpus: "wikisource".to_string(),
            title: self.title,
            author: vec![PoeTreeAuthor {
                name: self.author_name,
                born: self.resolved_born.or(self.inline_born),
                died: self.resolved_died.or(self.inline_died),
                wiki: self.wikidata_id,
            }],
            year_created: self.year_created,
            alt_titles: self.alt_titles,
            body,
            source: PoeTreeSource {
                url: self.url,
                license: "Public Domain / CC BY-SA 4.0".to_string(),
            },
        }
    }
}
