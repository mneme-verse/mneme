use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::sync::LazyLock;

use anyhow::{Context, Result};
use regex::Regex;
use serde::{Deserialize, Deserializer};
use zip::ZipArchive;

use crate::filter::norm_author_key;
use crate::schema::{AuthorInfo, ParsedPoem};

static RE_WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[а-яa-z0-9]+").unwrap());

const PRESERVED_COMMA_SUFFIXES: &[&str] = &[
    "jr.",
    "jr",
    "sr.",
    "sr",
    "ii",
    "iii",
    "iv",
    "v",
    "st.",
    "elder",
    "younger",
    "the elder",
    "the younger",
];

/// Extracts lowercase `ё -> е` and `ſ -> s` folded Cyrillic/Latin/digit word tokens.
pub fn norm_words(text: &str) -> Vec<String> {
    let lower = text.to_lowercase().replace('ё', "е").replace('ſ', "s");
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
    if poem.has_long_s {
        score -= 200;
    }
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

fn six_gram_dice(words_a: &[String], words_b: &[String]) -> (usize, usize, usize) {
    let set_a: HashSet<String> = all_six_grams(words_a).collect();
    let set_b: HashSet<String> = all_six_grams(words_b).collect();
    let shared = if set_a.len() <= set_b.len() {
        set_a.iter().filter(|g| set_b.contains(*g)).count()
    } else {
        set_b.iter().filter(|g| set_a.contains(*g)).count()
    };
    (shared, set_a.len(), set_b.len())
}

/// Collapses duplicate Wikisource editions of the same poem (same author)
/// by exact normalized body OR 6-word-gram Dice overlap (>= 0.40), keeping the
/// richest edition and merging distinct titles into `alt_titles`.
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
    let mut by_gram: HashMap<(String, String), Vec<usize>> = HashMap::new();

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
            let mut seen_sampled: HashSet<String> = HashSet::new();
            for gram in sampled_six_grams(&pm.words) {
                if seen_sampled.insert(gram.clone()) {
                    by_gram
                        .entry((pm.auth_key.clone(), gram))
                        .or_default()
                        .push(idx);
                }
            }
        }
    }

    let mut verified_pairs: HashSet<(usize, usize)> = HashSet::new();
    for (idx, pm) in meta.iter().enumerate() {
        if pm.words.len() < 6 {
            continue;
        }
        let mut seen_grams: HashSet<String> = HashSet::new();
        let mut candidate_peers: HashSet<usize> = HashSet::new();
        for gram in all_six_grams(&pm.words) {
            if !seen_grams.insert(gram.clone()) {
                continue;
            }
            let Some(peers) = by_gram.get(&(pm.auth_key.clone(), gram)) else {
                continue;
            };
            if peers.len() > 200 {
                continue;
            }
            for &prev in peers {
                if prev != idx && find(&mut parent, prev) != find(&mut parent, idx) {
                    candidate_peers.insert(prev);
                }
            }
        }
        for prev in candidate_peers {
            let pair = if prev < idx { (prev, idx) } else { (idx, prev) };
            if !verified_pairs.insert(pair) {
                continue;
            }
            let (shared, na, nb) = six_gram_dice(&meta[idx].words, &meta[prev].words);
            if shared > 0 && shared.saturating_mul(5) >= na.saturating_add(nb) {
                union(&mut parent, prev, idx);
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
                if let Some(other_year) = other.year_created {
                    winner.year_created = Some(match winner.year_created {
                        Some(wy) => wy.min(other_year),
                        None => other_year,
                    });
                }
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

/// Converts `"Poe, Edgar Allan"` to `"Edgar Allan Poe"` when a single non-suffix comma exists.
fn flip_last_first_name(raw: &str) -> Option<String> {
    let mut parts = raw.split(',');
    let last = parts.next()?.trim();
    let first = parts.next()?.trim();
    if parts.next().is_some() || last.is_empty() || first.is_empty() {
        return None;
    }
    let first_lower = first.to_lowercase();
    if PRESERVED_COMMA_SUFFIXES.contains(&first_lower.as_str()) {
        return None;
    }
    Some(format!("{first} {last}"))
}

#[derive(Debug)]
enum GramPosting {
    One(u32),
    Many(Vec<u32>),
}

/// Index built from an existing PoeTree corpus (`.zip` or directory).
#[derive(Debug, Default)]
pub struct PoeTreeIndex {
    pub poems_indexed: usize,
    pub exact_full: HashSet<String>,
    six_grams: HashMap<String, GramPosting>,
    poem_sampled_counts: Vec<u32>,
    /// Author metadata harvested from PoeTree records (`born`, `died`, `wikidata_id`).
    pub authors: HashMap<String, AuthorInfo>,
    /// Tracks ambiguous death years (`None` means conflicting death years were seen).
    died_tracker: HashMap<String, Option<i32>>,
    born_tracker: HashMap<String, Option<i32>>,
}

fn deserialize_opt_i32_lenient<'de, D>(deserializer: D) -> Result<Option<i32>, D::Error>
where
    D: Deserializer<'de>,
{
    let val: Option<serde_json::Value> = Option::deserialize(deserializer)?;
    let Some(v) = val else {
        return Ok(None);
    };
    match v {
        serde_json::Value::Number(n) => Ok(n.as_i64().and_then(|x| i32::try_from(x).ok())),
        serde_json::Value::String(s) => {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                return Ok(None);
            }
            if let Ok(year) = trimmed.parse::<i32>() {
                return Ok(Some(year));
            }
            // Handle simple 4-digit year prefix like "1849-10-07".
            if trimmed.len() >= 4
                && trimmed.as_bytes()[..4].iter().all(u8::is_ascii_digit)
                && let Ok(year) = trimmed[..4].parse::<i32>()
            {
                return Ok(Some(year));
            }
            Ok(None)
        }
        _ => Ok(None),
    }
}

#[derive(Deserialize)]
struct PoeTreeLightAuthor {
    #[serde(default)]
    name: Option<String>,
    #[serde(default, deserialize_with = "deserialize_opt_i32_lenient")]
    born: Option<i32>,
    #[serde(default, deserialize_with = "deserialize_opt_i32_lenient")]
    died: Option<i32>,
    #[serde(default)]
    wiki: Option<String>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum PoeTreeAuthorField {
    One(PoeTreeLightAuthor),
    Many(Vec<PoeTreeLightAuthor>),
}

#[derive(Deserialize)]
struct PoeTreeLight {
    #[serde(default)]
    duplicate: Option<serde_json::Value>,
    #[serde(default)]
    author: Option<PoeTreeAuthorField>,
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
        index.finalize_authors();
        Ok(index)
    }

    fn record_author_key(
        &mut self,
        key: String,
        born: Option<i32>,
        died: Option<i32>,
        wiki: Option<&str>,
    ) {
        if key.is_empty() {
            return;
        }
        if let Some(d) = died {
            self.died_tracker
                .entry(key.clone())
                .and_modify(|existing| {
                    if *existing != Some(d) {
                        *existing = None;
                    }
                })
                .or_insert(Some(d));
        }
        if let Some(b) = born {
            self.born_tracker
                .entry(key.clone())
                .and_modify(|existing| {
                    if *existing != Some(b) {
                        *existing = None;
                    }
                })
                .or_insert(Some(b));
        }
        if let Some(w) = wiki.filter(|s| !s.trim().is_empty()) {
            self.authors
                .entry(key)
                .and_modify(|info| {
                    if info.wikidata_id.is_none() {
                        info.wikidata_id = Some(w.to_string());
                    }
                })
                .or_insert(AuthorInfo {
                    born: None,
                    died: None,
                    wikidata_id: Some(w.to_string()),
                });
        }
    }

    fn finalize_authors(&mut self) {
        let died_map = std::mem::take(&mut self.died_tracker);
        for (key, died_opt) in died_map {
            if let Some(died) = died_opt {
                let born = self.born_tracker.get(&key).copied().flatten();
                self.authors
                    .entry(key)
                    .and_modify(|info| {
                        if info.died.is_none() {
                            info.died = Some(died);
                        }
                        if info.born.is_none() {
                            info.born = born;
                        }
                    })
                    .or_insert(AuthorInfo {
                        born,
                        died: Some(died),
                        wikidata_id: None,
                    });
            }
        }
        self.born_tracker.clear();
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
        // Harvest author life dates even before dedup filtering.
        let authors_vec: Vec<PoeTreeLightAuthor> = match doc.author {
            Some(PoeTreeAuthorField::One(a)) => vec![a],
            Some(PoeTreeAuthorField::Many(v)) => v,
            None => Vec::new(),
        };
        for a in authors_vec {
            let Some(name) = a.name.as_deref() else {
                continue;
            };
            let trimmed = name.trim();
            if trimmed.is_empty() || (a.born.is_none() && a.died.is_none() && a.wiki.is_none()) {
                continue;
            }
            let raw_key = norm_author_key(trimmed);
            self.record_author_key(raw_key, a.born, a.died, a.wiki.as_deref());
            if let Some(flipped) = flip_last_first_name(trimmed) {
                self.record_author_key(
                    norm_author_key(&flipped),
                    a.born,
                    a.died,
                    a.wiki.as_deref(),
                );
            }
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
        if words.len() < 6 {
            self.poem_sampled_counts.push(0);
            return;
        }
        let pid = self.poem_sampled_counts.len() as u32;
        let mut unique_grams: HashSet<String> = HashSet::new();
        for gram in sampled_six_grams(words) {
            if unique_grams.insert(gram.clone()) {
                match self.six_grams.get_mut(&gram) {
                    Some(GramPosting::One(first)) => {
                        let prev = *first;
                        self.six_grams
                            .insert(gram, GramPosting::Many(vec![prev, pid]));
                    }
                    Some(GramPosting::Many(list)) => {
                        list.push(pid);
                    }
                    None => {
                        self.six_grams.insert(gram, GramPosting::One(pid));
                    }
                }
            }
        }
        self.poem_sampled_counts.push(unique_grams.len() as u32);
    }

    pub fn matches_text(&self, body: &str) -> bool {
        let words = norm_words(body);
        if words.is_empty() {
            return false;
        }
        if self.exact_full.contains(&norm_full(&words)) {
            return true;
        }
        if words.len() < 6 {
            return false;
        }
        let cand_sampled = 1 + (words.len() - 6) / 3;
        let mut seen_grams: HashSet<String> = HashSet::new();
        let mut hits_by_pid: HashMap<u32, usize> = HashMap::new();
        for gram in all_six_grams(&words) {
            if !seen_grams.insert(gram.clone()) {
                continue;
            }
            match self.six_grams.get(&gram) {
                Some(GramPosting::One(pid)) => {
                    *hits_by_pid.entry(*pid).or_insert(0) += 1;
                }
                Some(GramPosting::Many(list)) if list.len() <= 500 => {
                    for &pid in list {
                        *hits_by_pid.entry(pid).or_insert(0) += 1;
                    }
                }
                _ => {}
            }
        }
        for (pid, hits) in hits_by_pid {
            let pt_sampled = self
                .poem_sampled_counts
                .get(pid as usize)
                .copied()
                .unwrap_or(0) as usize;
            if cand_sampled <= 2 && pt_sampled <= 2 && hits >= 1 {
                return true;
            }
            if hits >= 2 && hits.saturating_mul(40) >= cand_sampled.saturating_add(pt_sampled) * 7 {
                return true;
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
