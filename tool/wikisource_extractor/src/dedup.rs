use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::sync::LazyLock;

use anyhow::{Context, Result};
use regex::Regex;
use serde::Deserialize;
use zip::ZipArchive;

use crate::filter::norm_author_key;
use crate::schema::ParsedPoem;

static RE_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[а-яa-z0-9]+").unwrap());

/// Extracts lowercase `ё -> е` folded Cyrillic/Latin/digit word tokens.
pub fn norm_words(text: &str) -> Vec<String> {
    let lower = text.to_lowercase().replace('ё', "е");
    RE_WORD
        .find_iter(&lower)
        .map(|m| m.as_str().to_string())
        .collect()
}

pub fn norm_full(words: &[String]) -> String {
    words.concat()
}

/// First 6-word-gram plus every 3rd 6-word-gram for compact indexing.
pub fn sampled_six_grams(words: &[String]) -> Vec<String> {
    if words.len() < 6 {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(1 + (words.len() - 6) / 3);
    let mut i = 0;
    while i + 6 <= words.len() {
        out.push(words[i..i + 6].join(" "));
        i += 3;
    }
    out
}

pub fn all_six_grams(words: &[String]) -> impl Iterator<Item = String> + '_ {
    let end = words.len().saturating_sub(5);
    (0..end).map(move |i| words[i..i + 6].join(" "))
}

/// Score used to pick the canonical edition among duplicate Wikisource pages.
fn edition_score(poem: &ParsedPoem, word_count: usize) -> (i32, usize, std::cmp::Reverse<i64>) {
    let body = poem.body_text();
    let mut score = 0;
    if poem.has_yo_tag || body.contains('ё') || body.contains('Ё') {
        score += 100;
    }
    score += poem.quality;
    if poem.stanzas.len() > 1 {
        score += 50;
    }
    if poem.year_created.is_some() {
        score += 20;
    }
    if !poem.page_name.contains('/') {
        score += 15;
    }
    (score, word_count, std::cmp::Reverse(poem.identifier))
}

/// Collapses duplicate Wikisource editions of the same poem (same author)
/// by exact normalized body OR 6-word-gram overlap, keeping the richest edition
/// and merging distinct titles into `alt_titles`.
pub fn collapse_editions(mut poems: Vec<ParsedPoem>) -> (Vec<ParsedPoem>, usize) {
    // Deterministic ordering before grouping.
    poems.sort_by_key(|p| p.identifier);

    struct PoemMeta {
        auth_key: String,
        words: Vec<String>,
        full: String,
        score: (i32, usize, std::cmp::Reverse<i64>),
    }

    // Precompute words, exact hash, and score.
    let mut meta: Vec<PoemMeta> = Vec::with_capacity(poems.len());
    for p in &poems {
        let auth_key = norm_author_key(&p.author_name);
        let words = norm_words(&p.body_text());
        let full = norm_full(&words);
        let score = edition_score(p, words.len());
        meta.push(PoemMeta {
            auth_key,
            words,
            full,
            score,
        });
    }

    // Union-Find over poems belonging to the same author.
    let n = poems.len();
    let mut parent: Vec<usize> = (0..n).collect();

    fn find(parent: &mut [usize], mut x: usize) -> usize {
        while parent[x] != x {
            parent[x] = parent[parent[x]];
            x = parent[x];
        }
        x
    }

    fn union(parent: &mut [usize], a: usize, b: usize) {
        let ra = find(parent, a);
        let rb = find(parent, b);
        if ra != rb {
            parent[rb] = ra;
        }
    }

    let mut by_exact: HashMap<(String, String), usize> = HashMap::new();
    let mut by_gram: HashMap<(String, String), usize> = HashMap::new();

    for (idx, pm) in meta.iter().enumerate() {
        if !pm.full.is_empty() {
            let key = (pm.auth_key.clone(), pm.full.clone());
            if let Some(&prev) = by_exact.get(&key) {
                union(&mut parent, prev, idx);
            } else {
                by_exact.insert(key, idx);
            }
        }
        if pm.words.len() >= 6 {
            for gram in sampled_six_grams(&pm.words) {
                let key = (pm.auth_key.clone(), gram);
                if let Some(&prev) = by_gram.get(&key) {
                    union(&mut parent, prev, idx);
                } else {
                    by_gram.insert(key, idx);
                }
            }
        }
    }

    let mut groups: HashMap<usize, Vec<usize>> = HashMap::new();
    for i in 0..n {
        let root = find(&mut parent, i);
        groups.entry(root).or_default().push(i);
    }

    let mut winners: Vec<ParsedPoem> = Vec::with_capacity(groups.len());
    let mut collapsed = 0usize;

    let mut root_keys: Vec<usize> = groups.keys().copied().collect();
    root_keys.sort_unstable();

    let mut slots: Vec<Option<ParsedPoem>> = poems.into_iter().map(Some).collect();

    for root in root_keys {
        let indices = &groups[&root];
        let best_idx = *indices
            .iter()
            .max_by_key(|&&i| meta[i].score)
            .expect("group is non-empty");
        let mut winner = slots[best_idx].take().expect("slot present");
        let winner_title_lower = winner.title.trim().to_lowercase();
        let mut seen_titles: HashSet<String> = HashSet::new();
        seen_titles.insert(winner_title_lower);
        for t in &winner.alt_titles {
            seen_titles.insert(t.trim().to_lowercase());
        }

        for &idx in indices {
            if idx == best_idx {
                continue;
            }
            collapsed += 1;
            if let Some(other) = slots[idx].take() {
                let trimmed = other.title.trim();
                let lower = trimmed.to_lowercase();
                if !trimmed.is_empty() && seen_titles.insert(lower) {
                    winner.alt_titles.push(trimmed.to_string());
                }
                for alt in other.alt_titles {
                    let at = alt.trim();
                    let al = at.to_lowercase();
                    if !at.is_empty() && seen_titles.insert(al) {
                        winner.alt_titles.push(at.to_string());
                    }
                }
            }
        }
        winners.push(winner);
    }

    winners.sort_by_key(|p| p.identifier);
    (winners, collapsed)
}

/// Index built from an existing PoeTree Russian corpus (`.zip` or directory).
#[derive(Debug, Default)]
pub struct PoeTreeIndex {
    pub poems_indexed: usize,
    pub exact_full: HashSet<String>,
    pub six_grams: HashSet<String>,
}

#[derive(Deserialize)]
struct PoeTreeLight {
    #[serde(default)]
    duplicate: Option<serde_json::Value>,
    #[serde(default)]
    body: Vec<PoeTreeLightLine>,
}

#[derive(Deserialize)]
struct PoeTreeLightLine {
    #[serde(default)]
    text: Option<String>,
}

impl PoeTreeIndex {
    pub fn load(path: &Path) -> Result<Self> {
        let mut index = Self::default();
        if path.is_file() {
            let file = File::open(path)
                .with_context(|| format!("Failed to open PoeTree zip: {}", path.display()))?;
            let mut archive = ZipArchive::new(file)
                .with_context(|| format!("Failed to read PoeTree zip: {}", path.display()))?;
            for i in 0..archive.len() {
                let mut entry = archive.by_index(i)?;
                if !entry.name().ends_with(".json") {
                    continue;
                }
                let mut buf = Vec::new();
                entry.read_to_end(&mut buf)?;
                index.add_json_bytes(&buf);
            }
        } else if path.is_dir() {
            load_dir_recursive(path, &mut index)?;
        } else {
            anyhow::bail!("PoeTree path does not exist: {}", path.display());
        }
        Ok(index)
    }

    pub fn add_json_bytes(&mut self, bytes: &[u8]) {
        let Ok(doc) = serde_json::from_slice::<PoeTreeLight>(bytes) else {
            return;
        };
        if let Some(dup) = doc.duplicate
            && dup != serde_json::Value::Null
            && dup != serde_json::Value::Bool(false)
        {
            return;
        }
        let mut body = String::new();
        for line in doc.body {
            if let Some(t) = line.text {
                body.push_str(&t);
                body.push('\n');
            }
        }
        let words = norm_words(&body);
        if words.is_empty() {
            return;
        }
        self.add_words(&words);
    }

    pub fn add_words(&mut self, words: &[String]) {
        self.poems_indexed += 1;
        self.exact_full.insert(norm_full(words));
        for gram in sampled_six_grams(words) {
            self.six_grams.insert(gram);
        }
    }

    pub fn matches_text(&self, body: &str) -> bool {
        let words = norm_words(body);
        if words.is_empty() {
            return false;
        }
        if self.exact_full.contains(&norm_full(&words)) {
            return true;
        }
        if words.len() >= 6 {
            for gram in all_six_grams(&words) {
                if self.six_grams.contains(&gram) {
                    return true;
                }
            }
        }
        false
    }
}

fn load_dir_recursive(dir: &Path, index: &mut PoeTreeIndex) -> Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let p = entry.path();
        if p.is_dir() {
            if p.file_name().and_then(|s| s.to_str()) == Some("wikisource") {
                continue;
            }
            load_dir_recursive(&p, index)?;
        } else if p.extension().and_then(|s| s.to_str()) == Some("json") {
            let fname = p.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if fname.starts_with("ws_") {
                continue;
            }
            let bytes = std::fs::read(&p)?;
            index.add_json_bytes(&bytes);
        }
    }
    Ok(())
}
