use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, BufWriter, IsTerminal, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use clap::Parser;
use flate2::Compression;
use flate2::read::MultiGzDecoder;
use flate2::write::GzEncoder;
use rayon::prelude::*;
use unicode_normalization::UnicodeNormalization;

const CHUNK_TARGET_BYTES: usize = 8 * 1024 * 1024;
const PROGRESS_TTY_INTERVAL: Duration = Duration::from_millis(250);
const PROGRESS_NON_TTY_INTERVAL: Duration = Duration::from_secs(10);

const SKIP_NAMESPACE_PREFIXES: &[&str] = &[
    "special",
    "talk",
    "user",
    "user talk",
    "file",
    "file talk",
    "template",
    "template talk",
    "category",
    "category talk",
    "help",
    "help talk",
    "mediawiki",
    "mediawiki talk",
    "portal",
    "portal talk",
    "module",
    "module talk",
    "index",
    "index talk",
    "page",
    "page talk",
    "wikipedia",
    "wikipedia talk",
    "wikisource",
    "wikisource talk",
    "draft",
    "draft talk",
    "project",
    "project talk",
    // Russian
    "служебная",
    "обсуждение",
    "участник",
    "обсуждение участника",
    "файл",
    "обсуждение файла",
    "шаблон",
    "обсуждение шаблона",
    "категория",
    "обсуждение категории",
    "справка",
    "википедия",
    "обсуждение википедии",
    "витека",
    "викитека",
    "обсуждение викитеки",
    "страница",
    "индекс",
    "портал",
    "модуль",
    // German
    "spezial",
    "diskussion",
    "benutzer",
    "datei",
    "vorlage",
    "kategorie",
    "hilfe",
    "seite",
    // Czech / Slovak / Slovenian
    "speciální",
    "diskuse",
    "wikipedista",
    "soubor",
    "šablona",
    "nápověda",
    "stránka",
    "posebno",
    "pogovor",
    "uporabnik",
    "slika",
    "predloga",
    "kategorija",
    "stran",
    // Hungarian
    "speciális",
    "vita",
    "szerkesztő",
    "fájl",
    "sablon",
    "kategória",
    "segítség",
    "oldal",
    // Norwegian
    "spesial",
    "bruker",
    "fil",
    "mal",
    "kategori",
    "hjelp",
    "side",
    // Portuguese
    "especial",
    "discussão",
    "usuário",
    "utilizador",
    "ficheiro",
    "arquivo",
    "predefinição",
    "categoria",
    "ajuda",
    "página",
    "wikipédia",
];

const AUTHOR_NAMESPACE_PREFIXES: &[&str] = &[
    "author",
    "автор",
    "autor",
    "forfatter",
    "szerző",
    "avtor",
    "verfasser",
];

#[derive(Debug, Parser)]
#[command(
    name = "pageview_aggregator",
    about = "Fast parallel Wikimedia pageview_complete aggregator with live progress reporting."
)]
struct Args {
    /// Target wiki code (repeatable, e.g. --wiki ru.wikipedia --wiki ru.wikisource).
    #[arg(long = "wiki", required = true)]
    wikis: Vec<String>,

    /// Optional newline-delimited UTF-8 file of pre-normalized candidate base titles.
    #[arg(long = "allowed-bases-file")]
    allowed_bases_file: Option<PathBuf>,

    /// Optional JSON output path (prints to stdout when omitted).
    #[arg(long = "output", short = 'o')]
    output: Option<PathBuf>,

    /// Optional directory to emit compact per-language `<lang>.txt.gz` filtered dumps.
    #[arg(long = "filter-dump-dir")]
    filter_dump_dir: Option<PathBuf>,

    /// Stop reading a sorted Wikimedia dump once the wiki column passes the max target wiki.
    #[arg(long = "early-stop")]
    early_stop: bool,

    /// Optional label shown in progress output (useful for stdin streams).
    #[arg(long = "label")]
    label: Option<String>,

    /// Optional expected input size in bytes (enables percentage/ETA for stdin).
    #[arg(long = "total-bytes")]
    total_bytes: Option<u64>,

    /// Input dump file paths (.bz2, .gz, plain), or "-" for uncompressed stdin.
    #[arg(required = true)]
    inputs: Vec<PathBuf>,
}

struct MatcherConfig {
    target_wikis: HashSet<Vec<u8>>,
    max_target_wiki: Option<Vec<u8>>,
    early_stop: bool,
    skip_namespaces: HashSet<&'static str>,
    author_namespaces: HashSet<&'static str>,
    allowed_norm_bases: Option<HashSet<String>>,
}

impl MatcherConfig {
    #[cfg(test)]
    fn new(wikis: &[String], allowed_norm_bases: Option<HashSet<String>>) -> Self {
        Self::with_early_stop(wikis, allowed_norm_bases, false)
    }

    fn with_early_stop(
        wikis: &[String],
        allowed_norm_bases: Option<HashSet<String>>,
        early_stop: bool,
    ) -> Self {
        let target_wikis: HashSet<Vec<u8>> = wikis
            .iter()
            .map(|w| w.trim().to_ascii_lowercase().into_bytes())
            .filter(|w| !w.is_empty())
            .collect();
        let max_target_wiki = target_wikis.iter().max().cloned();
        let skip_namespaces = SKIP_NAMESPACE_PREFIXES.iter().copied().collect();
        let author_namespaces = AUTHOR_NAMESPACE_PREFIXES.iter().copied().collect();
        Self {
            target_wikis,
            max_target_wiki,
            early_stop,
            skip_namespaces,
            author_namespaces,
            allowed_norm_bases,
        }
    }
}

struct CountingReader<R: Read> {
    inner: R,
    counter: Arc<AtomicU64>,
}

impl<R: Read> CountingReader<R> {
    fn new(inner: R, counter: Arc<AtomicU64>) -> Self {
        Self { inner, counter }
    }
}

impl<R: Read> Read for CountingReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(buf)?;
        if n > 0 {
            self.counter.fetch_add(n as u64, Ordering::Relaxed);
        }
        Ok(n)
    }
}

struct ProgressState {
    label: String,
    total_bytes: Option<u64>,
    bytes_read: Arc<AtomicU64>,
    lines_seen: Arc<AtomicU64>,
    matched_titles: Arc<AtomicU64>,
    started: Instant,
    is_tty: bool,
}

impl ProgressState {
    fn new(label: String, total_bytes: Option<u64>, bytes_read: Arc<AtomicU64>) -> Self {
        Self {
            label,
            total_bytes,
            bytes_read,
            lines_seen: Arc::new(AtomicU64::new(0)),
            matched_titles: Arc::new(AtomicU64::new(0)),
            started: Instant::now(),
            is_tty: io::stderr().is_terminal(),
        }
    }

    fn render(&self, done: bool) {
        let read = self.bytes_read.load(Ordering::Relaxed);
        let lines = self.lines_seen.load(Ordering::Relaxed);
        let matched = self.matched_titles.load(Ordering::Relaxed);
        let elapsed = self.started.elapsed().as_secs_f64().max(0.001);
        let rate = read as f64 / elapsed;

        let line = if let Some(total) = self.total_bytes.filter(|&t| t > 0) {
            let clamped = read.min(total);
            let frac = (clamped as f64 / total as f64).clamp(0.0, 1.0);
            let pct = frac * 100.0;
            let bar_width = 20usize;
            let filled = (frac * bar_width as f64).round() as usize;
            let bar = format!(
                "{}{}",
                "█".repeat(filled.min(bar_width)),
                "░".repeat(bar_width.saturating_sub(filled))
            );
            let eta_str = if done {
                "done".to_string()
            } else if rate > 1.0 {
                let rem = total.saturating_sub(clamped) as f64 / rate;
                format!("ETA {}", format_duration(rem))
            } else {
                "ETA --".to_string()
            };
            format!(
                "{} [{}] {:5.1}% {}/{} | {}/s | {} | {} lines | {} matched",
                self.label,
                bar,
                pct,
                format_bytes(clamped),
                format_bytes(total),
                format_bytes(rate as u64),
                eta_str,
                format_count(lines),
                format_count(matched),
            )
        } else {
            let status = if done {
                format!("done in {}", format_duration(elapsed))
            } else {
                format!("elapsed {}", format_duration(elapsed))
            };
            format!(
                "{} {} | {}/s | {} | {} lines | {} matched",
                self.label,
                format_bytes(read),
                format_bytes(rate as u64),
                status,
                format_count(lines),
                format_count(matched),
            )
        };

        let mut stderr = io::stderr().lock();
        if self.is_tty {
            if done {
                let _ = writeln!(stderr, "\r{line:<110}");
            } else {
                let _ = write!(stderr, "\r{line:<110}");
            }
        } else {
            let _ = writeln!(stderr, "{line}");
        }
        let _ = stderr.flush();
    }
}

fn spawn_progress_reporter(
    state: Arc<ProgressState>,
    stop: Arc<AtomicBool>,
) -> thread::JoinHandle<()> {
    let interval = if state.is_tty {
        PROGRESS_TTY_INTERVAL
    } else {
        PROGRESS_NON_TTY_INTERVAL
    };
    thread::spawn(move || {
        let mut last_print = Instant::now();
        while !stop.load(Ordering::Relaxed) {
            thread::sleep(Duration::from_millis(100));
            if stop.load(Ordering::Relaxed) {
                break;
            }
            if last_print.elapsed() >= interval {
                state.render(false);
                last_print = Instant::now();
            }
        }
        state.render(true);
    })
}

fn format_bytes(bytes: u64) -> String {
    const KB: f64 = 1024.0;
    const MB: f64 = KB * 1024.0;
    const GB: f64 = MB * 1024.0;
    let b = bytes as f64;
    if b >= GB {
        format!("{:.2} GB", b / GB)
    } else if b >= MB {
        format!("{:.1} MB", b / MB)
    } else if b >= KB {
        format!("{:.0} KB", b / KB)
    } else {
        format!("{bytes} B")
    }
}

fn format_duration(seconds: f64) -> String {
    let secs = seconds.max(0.0).round() as u64;
    let h = secs / 3600;
    let m = (secs % 3600) / 60;
    let s = secs % 60;
    if h > 0 {
        format!("{h}h{m:02}m{s:02}s")
    } else if m > 0 {
        format!("{m}m{s:02}s")
    } else {
        format!("{s}s")
    }
}

fn format_count(n: u64) -> String {
    let s = n.to_string();
    let mut out = String::with_capacity(s.len() + s.len() / 3);
    for (i, ch) in s.chars().enumerate() {
        if i > 0 && (s.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(ch);
    }
    out
}

#[inline]
fn is_valid_access(access: &[u8]) -> bool {
    access == b"desktop" || access == b"mobile-web" || access == b"mobile-app"
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Percent-decodes valid `%XX` sequences while leaving malformed `%` intact,
/// matching Python's `urllib.parse.unquote`.
fn percent_decode(raw: &[u8]) -> String {
    if !raw.contains(&b'%') {
        return String::from_utf8_lossy(raw).into_owned();
    }
    let mut out = Vec::with_capacity(raw.len());
    let mut i = 0;
    while i < raw.len() {
        if raw[i] == b'%'
            && i + 2 < raw.len()
            && let (Some(hi), Some(lo)) = (hex_val(raw[i + 1]), hex_val(raw[i + 2]))
        {
            out.push((hi << 4) | lo);
            i += 3;
            continue;
        }
        out.push(raw[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Splits a Wikimedia title into `(optional_lowercase_namespace, rest)`.
fn split_namespace(title: &str) -> (Option<String>, &str) {
    let Some((prefix, rest)) = title.split_once(':') else {
        return (None, title);
    };
    if rest.is_empty() {
        return (None, title);
    }
    (Some(prefix.trim().to_lowercase()), rest.trim())
}

/// Normalizes titles identically to `build_popularity.normalize_title`:
/// NFC, `_` -> ` `, `ё`/`Ё` -> `е`, lowercase, collapsed whitespace,
/// stripped leading/trailing non-alphanumeric punctuation.
fn normalize_title(text: &str) -> String {
    if text.is_ascii() {
        let s = text.trim();
        if !s.is_empty()
            && !s.contains("  ")
            && !s.contains('_')
            && !s.contains('\t')
            && !s.contains('\n')
            && !s.contains('\r')
            && s.as_bytes()[0].is_ascii_alphanumeric()
            && s.as_bytes()[s.len() - 1].is_ascii_alphanumeric()
        {
            return s.to_ascii_lowercase();
        }
    }

    let mut folded = String::with_capacity(text.len());
    let mut prev_ws = true;
    for ch in text.nfc() {
        let mapped = match ch {
            '_' => ' ',
            'ё' | 'Ё' => 'е',
            other => other,
        };
        if mapped.is_whitespace() {
            if !prev_ws {
                folded.push(' ');
                prev_ws = true;
            }
        } else {
            for lc in mapped.to_lowercase() {
                folded.push(lc);
            }
            prev_ws = false;
        }
    }
    let folded = folded.trim_end();
    let stripped = folded.trim_matches(|c: char| !c.is_alphanumeric());
    if stripped.is_empty() {
        folded.to_string()
    } else {
        stripped.to_string()
    }
}

fn title_matches_allowed(title: &str, cfg: &MatcherConfig, allowed: &HashSet<String>) -> bool {
    if title.contains(':') {
        let (ns, rest) = split_namespace(title);
        if let Some(ns_str) = ns
            && cfg.author_namespaces.contains(ns_str.as_str())
        {
            return allowed.contains(&normalize_title(rest));
        }
    }
    if allowed.contains(&normalize_title(title)) {
        return true;
    }
    if title.ends_with(')')
        && let Some(paren_idx) = title.rfind('(')
        && paren_idx > 0
    {
        let qual = &title[paren_idx + 1..title.len() - 1];
        if !qual.contains('(') && !qual.contains(')') {
            return allowed.contains(&normalize_title(&title[..paren_idx]));
        }
    }
    false
}

fn resolve_dump_targets(wiki: &str, raw_title: &[u8], cfg: &MatcherConfig) -> Vec<String> {
    let decoded = percent_decode(raw_title);
    let title = decoded.replace('_', " ");
    let title = title.trim();
    if title.is_empty() || title == "-" {
        return Vec::new();
    }

    let (ns, _rest) = split_namespace(title);
    if let Some(ns_str) = ns
        && cfg.skip_namespaces.contains(ns_str.as_str())
    {
        return Vec::new();
    }

    let mut targets = Vec::new();
    match &cfg.allowed_norm_bases {
        None => targets.push(title.to_string()),
        Some(allowed) => {
            if title_matches_allowed(title, cfg, allowed) {
                targets.push(title.to_string());
            }
        }
    }

    if wiki.ends_with(".wikisource")
        && let Some((raw_parent, _)) = title.split_once('/')
    {
        let parent = raw_parent.trim();
        if !parent.is_empty() {
            let (p_ns, p_rest) = split_namespace(parent);
            let is_author_page = p_ns
                .as_deref()
                .is_some_and(|n| cfg.author_namespaces.contains(n))
                && !p_rest.is_empty();
            let is_qualified_work = p_ns.is_none() && parent.ends_with(')');
            if is_author_page || is_qualified_work {
                let allowed_ok = match &cfg.allowed_norm_bases {
                    None => true,
                    Some(allowed) => title_matches_allowed(parent, cfg, allowed),
                };
                if allowed_ok {
                    targets.push(parent.to_string());
                }
            }
        }
    }
    targets
}

fn parse_u64_ascii(bytes: &[u8]) -> Option<u64> {
    if bytes.is_empty() {
        return None;
    }
    let mut val: u64 = 0;
    for &b in bytes {
        if !b.is_ascii_digit() {
            return None;
        }
        val = val.checked_mul(10)?.checked_add((b - b'0') as u64)?;
    }
    Some(val)
}

fn parse_chunk(
    chunk: &[u8],
    cfg: &MatcherConfig,
) -> (HashMap<String, HashMap<String, u64>>, u64, u64) {
    let mut local: HashMap<String, HashMap<String, u64>> = HashMap::new();
    let mut prev_wiki: Vec<u8> = Vec::new();
    let mut prev_raw_title: Vec<u8> = Vec::new();
    let mut prev_wiki_str = String::new();
    let mut prev_targets: Vec<String> = Vec::new();
    let mut lines_seen: u64 = 0;
    let mut matched_hits: u64 = 0;

    for raw_line in chunk.split(|&b| b == b'\n') {
        if raw_line.is_empty() {
            continue;
        }
        lines_seen += 1;
        let line = raw_line.strip_suffix(b"\r").unwrap_or(raw_line);

        // Extract up to 6 space-delimited columns without allocating a Vec.
        let mut cols: [&[u8]; 6] = [&[]; 6];
        let mut n_cols = 0usize;
        let mut too_many = false;
        for part in line.split(|&b| b == b' ') {
            if n_cols == 6 {
                too_many = true;
                break;
            }
            cols[n_cols] = part;
            n_cols += 1;
        }
        if too_many || (n_cols != 5 && n_cols != 6) {
            continue;
        }

        let access = cols[n_cols - 3];
        if !is_valid_access(access) {
            continue;
        }

        let wiki_raw = cols[0];
        let wiki_lower: Vec<u8> = wiki_raw.iter().map(|b| b.to_ascii_lowercase()).collect();
        if !cfg.target_wikis.contains(&wiki_lower) {
            continue;
        }

        let raw_title = cols[1];
        if wiki_lower != prev_wiki || raw_title != prev_raw_title.as_slice() {
            prev_wiki.clear();
            prev_wiki.extend_from_slice(&wiki_lower);
            prev_raw_title.clear();
            prev_raw_title.extend_from_slice(raw_title);
            prev_wiki_str = String::from_utf8_lossy(&wiki_lower).into_owned();
            prev_targets = resolve_dump_targets(&prev_wiki_str, raw_title, cfg);
        }
        if prev_targets.is_empty() {
            continue;
        }

        let Some(views) = parse_u64_ascii(cols[n_cols - 2]) else {
            continue;
        };
        if views == 0 {
            continue;
        }

        matched_hits += 1;
        let bucket = local.entry(prev_wiki_str.clone()).or_default();
        for target in &prev_targets {
            *bucket.entry(target.clone()).or_insert(0) += views;
        }
    }

    (local, lines_seen, matched_hits)
}

fn read_newline_aligned_chunk<R: Read>(reader: &mut R, target_bytes: usize) -> Result<Vec<u8>> {
    let mut buf = Vec::with_capacity(target_bytes + 4096);
    let mut take = reader.by_ref().take(target_bytes as u64);
    take.read_to_end(&mut buf)?;
    if buf.is_empty() || *buf.last().unwrap_or(&b'\n') == b'\n' {
        return Ok(buf);
    }
    // Finish the trailing line so lines never split across chunks.
    let mut byte = [0u8; 1];
    loop {
        match reader.read(&mut byte)? {
            0 => break,
            _ => {
                buf.push(byte[0]);
                if byte[0] == b'\n' {
                    break;
                }
            }
        }
    }
    Ok(buf)
}

fn merge_maps(
    dst: &mut HashMap<String, HashMap<String, u64>>,
    src: HashMap<String, HashMap<String, u64>>,
) {
    for (wiki, titles) in src {
        let bucket = dst.entry(wiki).or_default();
        for (title, count) in titles {
            *bucket.entry(title).or_insert(0) += count;
        }
    }
}

fn first_line_wiki_lower(chunk: &[u8]) -> Option<Vec<u8>> {
    for raw_line in chunk.split(|&b| b == b'\n') {
        if raw_line.is_empty() {
            continue;
        }
        let line = raw_line.strip_suffix(b"\r").unwrap_or(raw_line);
        let wiki_raw = line.split(|&b| b == b' ').next()?;
        if wiki_raw.is_empty() {
            continue;
        }
        return Some(wiki_raw.iter().map(|b| b.to_ascii_lowercase()).collect());
    }
    None
}

fn process_reader<R: Read>(
    mut reader: R,
    cfg: &MatcherConfig,
    progress: &ProgressState,
    totals: &mut HashMap<String, HashMap<String, u64>>,
) -> Result<bool> {
    let batch_size = (rayon::current_num_threads() * 2).max(4);
    let mut batch: Vec<Vec<u8>> = Vec::with_capacity(batch_size);
    let mut stopped_early = false;

    let flush_batch = |chunks: &mut Vec<Vec<u8>>,
                       dst: &mut HashMap<String, HashMap<String, u64>>| {
        if chunks.is_empty() {
            return;
        }
        let results: Vec<_> = chunks
            .par_iter()
            .map(|chunk| parse_chunk(chunk, cfg))
            .collect();
        chunks.clear();
        let mut lines_delta = 0u64;
        let mut matched_delta = 0u64;
        for (map, l, m) in results {
            merge_maps(dst, map);
            lines_delta += l;
            matched_delta += m;
        }
        progress
            .lines_seen
            .fetch_add(lines_delta, Ordering::Relaxed);
        progress
            .matched_titles
            .fetch_add(matched_delta, Ordering::Relaxed);
    };

    loop {
        let chunk = read_newline_aligned_chunk(&mut reader, CHUNK_TARGET_BYTES)?;
        if chunk.is_empty() {
            break;
        }
        if cfg.early_stop
            && let Some(max_w) = &cfg.max_target_wiki
            && let Some(first_w) = first_line_wiki_lower(&chunk)
            && first_w.as_slice() > max_w.as_slice()
        {
            stopped_early = true;
            break;
        }
        batch.push(chunk);
        if batch.len() >= batch_size {
            flush_batch(&mut batch, totals);
        }
    }
    flush_batch(&mut batch, totals);
    Ok(stopped_early)
}

fn filter_reader_to_dir<R: Read>(
    mut reader: R,
    cfg: &MatcherConfig,
    out_dir: &Path,
    progress: &ProgressState,
) -> Result<bool> {
    fs::create_dir_all(out_dir)
        .with_context(|| format!("Failed to create filter output dir {}", out_dir.display()))?;

    let mut writers: HashMap<String, GzEncoder<BufWriter<File>>> = HashMap::new();
    for wiki_bytes in &cfg.target_wikis {
        let wiki_str = String::from_utf8_lossy(wiki_bytes);
        let lang = wiki_str
            .split('.')
            .next()
            .unwrap_or(wiki_str.as_ref())
            .to_string();
        if lang.is_empty() || writers.contains_key(&lang) {
            continue;
        }
        let path = out_dir.join(format!("{lang}.txt.gz"));
        let file = File::create(&path)
            .with_context(|| format!("Failed to create filtered dump {}", path.display()))?;
        let enc = GzEncoder::new(
            BufWriter::with_capacity(1024 * 1024, file),
            Compression::fast(),
        );
        writers.insert(lang, enc);
    }

    let mut cur_wiki: Vec<u8> = Vec::new();
    let mut cur_lang = String::new();
    let mut cur_title: Vec<u8> = Vec::new();
    let mut cur_views: u64 = 0;
    let mut stopped_early = false;

    let flush_cur = |writers: &mut HashMap<String, GzEncoder<BufWriter<File>>>,
                     wiki: &[u8],
                     lang: &str,
                     title: &[u8],
                     views: &mut u64|
     -> Result<u64> {
        if *views == 0 || title.is_empty() || wiki.is_empty() {
            *views = 0;
            return Ok(0);
        }
        let v = *views;
        *views = 0;
        if let Some(enc) = writers.get_mut(lang) {
            enc.write_all(wiki)?;
            enc.write_all(b" ")?;
            enc.write_all(title)?;
            writeln!(enc, " desktop {v} A1")?;
            return Ok(1);
        }
        Ok(0)
    };

    loop {
        let chunk = read_newline_aligned_chunk(&mut reader, CHUNK_TARGET_BYTES)?;
        if chunk.is_empty() {
            break;
        }
        if cfg.early_stop
            && let Some(max_w) = &cfg.max_target_wiki
            && let Some(first_w) = first_line_wiki_lower(&chunk)
            && first_w.as_slice() > max_w.as_slice()
        {
            stopped_early = true;
            break;
        }

        let mut lines_delta = 0u64;
        let mut matched_delta = 0u64;
        for raw_line in chunk.split(|&b| b == b'\n') {
            if raw_line.is_empty() {
                continue;
            }
            lines_delta += 1;
            let line = raw_line.strip_suffix(b"\r").unwrap_or(raw_line);
            let mut cols: [&[u8]; 6] = [&[]; 6];
            let mut n_cols = 0usize;
            let mut too_many = false;
            for part in line.split(|&b| b == b' ') {
                if n_cols == 6 {
                    too_many = true;
                    break;
                }
                cols[n_cols] = part;
                n_cols += 1;
            }
            if too_many || (n_cols != 5 && n_cols != 6) {
                continue;
            }
            let access = cols[n_cols - 3];
            if !is_valid_access(access) {
                continue;
            }
            let wiki_lower: Vec<u8> = cols[0].iter().map(|b| b.to_ascii_lowercase()).collect();
            if cfg.early_stop
                && let Some(max_w) = &cfg.max_target_wiki
                && wiki_lower.as_slice() > max_w.as_slice()
            {
                stopped_early = true;
                break;
            }
            if !cfg.target_wikis.contains(&wiki_lower) {
                continue;
            }
            let raw_title = cols[1];
            let decoded = percent_decode(raw_title);
            let title_norm = decoded.replace('_', " ");
            let trimmed = title_norm.trim();
            if trimmed.is_empty() || trimmed == "-" {
                continue;
            }
            let (ns, _rest) = split_namespace(trimmed);
            if let Some(ns_str) = ns
                && cfg.skip_namespaces.contains(ns_str.as_str())
            {
                continue;
            }
            let Some(views) = parse_u64_ascii(cols[n_cols - 2]) else {
                continue;
            };
            if views == 0 {
                continue;
            }

            if wiki_lower == cur_wiki && raw_title == cur_title.as_slice() {
                cur_views = cur_views.saturating_add(views);
            } else {
                matched_delta += flush_cur(
                    &mut writers,
                    &cur_wiki,
                    &cur_lang,
                    &cur_title,
                    &mut cur_views,
                )?;
                cur_wiki = wiki_lower;
                let wiki_str = String::from_utf8_lossy(&cur_wiki);
                cur_lang = wiki_str
                    .split('.')
                    .next()
                    .unwrap_or(wiki_str.as_ref())
                    .to_string();
                cur_title.clear();
                cur_title.extend_from_slice(raw_title);
                cur_views = views;
            }
        }
        progress
            .lines_seen
            .fetch_add(lines_delta, Ordering::Relaxed);
        progress
            .matched_titles
            .fetch_add(matched_delta, Ordering::Relaxed);
        if stopped_early {
            break;
        }
    }

    let final_matched = flush_cur(
        &mut writers,
        &cur_wiki,
        &cur_lang,
        &cur_title,
        &mut cur_views,
    )?;
    progress
        .matched_titles
        .fetch_add(final_matched, Ordering::Relaxed);

    for (_lang, enc) in writers {
        let mut bw = enc.finish().context("Failed finishing gzip stream")?;
        bw.flush().context("Failed flushing filtered dump")?;
    }
    Ok(stopped_early)
}

fn find_bzip2_tool() -> Option<&'static str> {
    ["lbzip2", "bzip2"].into_iter().find(|&candidate| {
        Command::new(candidate)
            .arg("--version")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok()
    })
}

fn process_input(
    input: &Path,
    cfg: &MatcherConfig,
    label_override: Option<&str>,
    total_bytes_override: Option<u64>,
    totals: &mut HashMap<String, HashMap<String, u64>>,
    filter_dump_dir: Option<&Path>,
) -> Result<()> {
    let bytes_read = Arc::new(AtomicU64::new(0));
    let is_stdin = input == Path::new("-");

    let (label, total_bytes) = if is_stdin {
        (
            label_override.unwrap_or("stdin").to_string(),
            total_bytes_override,
        )
    } else {
        let size = fs::metadata(input)
            .with_context(|| format!("Failed to stat {}", input.display()))?
            .len();
        let name = label_override
            .map(str::to_string)
            .or_else(|| input.file_name().map(|n| n.to_string_lossy().into_owned()))
            .unwrap_or_else(|| input.display().to_string());
        (name, total_bytes_override.or(Some(size)))
    };

    let progress = Arc::new(ProgressState::new(
        label,
        total_bytes,
        Arc::clone(&bytes_read),
    ));
    let stop = Arc::new(AtomicBool::new(false));
    let reporter = spawn_progress_reporter(Arc::clone(&progress), Arc::clone(&stop));

    let res = if is_stdin {
        let stdin = io::stdin();
        let reader = BufReader::with_capacity(
            1024 * 1024,
            CountingReader::new(stdin.lock(), Arc::clone(&bytes_read)),
        );
        if let Some(dir) = filter_dump_dir {
            filter_reader_to_dir(reader, cfg, dir, &progress)
        } else {
            process_reader(reader, cfg, &progress, totals)
        }
    } else {
        let ext = input
            .extension()
            .and_then(|e| e.to_str())
            .map(|s| s.to_ascii_lowercase())
            .unwrap_or_default();
        if ext == "bz2" {
            process_bz2_file(
                input,
                cfg,
                &progress,
                Arc::clone(&bytes_read),
                totals,
                filter_dump_dir,
            )
        } else if ext == "gz" {
            let file =
                File::open(input).with_context(|| format!("Failed to open {}", input.display()))?;
            let counting = CountingReader::new(file, Arc::clone(&bytes_read));
            let decoder = MultiGzDecoder::new(counting);
            let reader = BufReader::with_capacity(1024 * 1024, decoder);
            if let Some(dir) = filter_dump_dir {
                filter_reader_to_dir(reader, cfg, dir, &progress)
            } else {
                process_reader(reader, cfg, &progress, totals)
            }
        } else {
            let file =
                File::open(input).with_context(|| format!("Failed to open {}", input.display()))?;
            let reader = BufReader::with_capacity(
                1024 * 1024,
                CountingReader::new(file, Arc::clone(&bytes_read)),
            );
            if let Some(dir) = filter_dump_dir {
                filter_reader_to_dir(reader, cfg, dir, &progress)
            } else {
                process_reader(reader, cfg, &progress, totals)
            }
        }
    };

    stop.store(true, Ordering::Relaxed);
    let _ = reporter.join();
    res.map(|_| ())
}

fn process_bz2_file(
    input: &Path,
    cfg: &MatcherConfig,
    progress: &ProgressState,
    bytes_read: Arc<AtomicU64>,
    totals: &mut HashMap<String, HashMap<String, u64>>,
    filter_dump_dir: Option<&Path>,
) -> Result<bool> {
    let Some(tool) = find_bzip2_tool() else {
        bail!(
            "Neither lbzip2 nor bzip2 found on PATH for decompressing {}",
            input.display()
        );
    };
    let mut child = Command::new(tool)
        .arg("-dc")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .with_context(|| format!("Failed to spawn {tool} -dc"))?;

    let child_stdin = child.stdin.take().context("Missing child stdin")?;
    let child_stdout = child.stdout.take().context("Missing child stdout")?;
    let input_path = input.to_path_buf();

    let feeder = thread::spawn(move || -> Result<()> {
        let file = File::open(&input_path)
            .with_context(|| format!("Failed to open {}", input_path.display()))?;
        let mut reader = CountingReader::new(file, bytes_read);
        let mut writer = io::BufWriter::with_capacity(1024 * 1024, child_stdin);
        let mut buf = vec![0u8; 1024 * 1024];
        loop {
            let n = reader.read(&mut buf)?;
            if n == 0 {
                break;
            }
            if let Err(e) = writer.write_all(&buf[..n]) {
                if e.kind() == io::ErrorKind::BrokenPipe {
                    break;
                }
                return Err(e.into());
            }
        }
        let _ = writer.flush();
        Ok(())
    });

    let read_res = if let Some(dir) = filter_dump_dir {
        filter_reader_to_dir(
            BufReader::with_capacity(1024 * 1024, child_stdout),
            cfg,
            dir,
            progress,
        )
    } else {
        process_reader(
            BufReader::with_capacity(1024 * 1024, child_stdout),
            cfg,
            progress,
            totals,
        )
    };
    let stopped_early = read_res?;
    if stopped_early {
        let _ = child.kill();
    }
    let output = child
        .wait_with_output()
        .context("Failed waiting for bzip2")?;
    let feeder_res = feeder
        .join()
        .map_err(|_| anyhow::anyhow!("bz2 feeder thread panicked"))?;

    if !stopped_early {
        feeder_res?;
        if !output.status.success() {
            let err = String::from_utf8_lossy(&output.stderr);
            bail!(
                "{tool} failed on {} (exit {:?}): {}",
                input.display(),
                output.status.code(),
                err.trim()
            );
        }
    }
    Ok(stopped_early)
}

fn load_allowed_bases(path: &Path) -> Result<HashSet<String>> {
    let file = File::open(path).with_context(|| format!("Failed to open {}", path.display()))?;
    let reader = BufReader::new(file);
    let mut set = HashSet::new();
    for line in reader.lines() {
        let line = line?;
        let trimmed = line.trim();
        if !trimmed.is_empty() {
            set.insert(trimmed.to_string());
        }
    }
    Ok(set)
}

fn main() -> Result<()> {
    let args = Args::parse();
    let allowed = match &args.allowed_bases_file {
        Some(path) => Some(load_allowed_bases(path)?),
        None => None,
    };
    let cfg = MatcherConfig::with_early_stop(&args.wikis, allowed, args.early_stop);

    let mut totals: HashMap<String, HashMap<String, u64>> = HashMap::new();
    for input in &args.inputs {
        process_input(
            input,
            &cfg,
            args.label.as_deref(),
            args.total_bytes,
            &mut totals,
            args.filter_dump_dir.as_deref(),
        )?;
    }

    if args.filter_dump_dir.is_some() {
        return Ok(());
    }

    let json = serde_json::to_vec(&totals).context("Failed to serialize aggregated views JSON")?;
    if let Some(output_path) = &args.output {
        if let Some(parent) = output_path.parent().filter(|p| !p.as_os_str().is_empty()) {
            fs::create_dir_all(parent)?;
        }
        let mut file = File::create(output_path)
            .with_context(|| format!("Failed to create {}", output_path.display()))?;
        file.write_all(&json)?;
    } else {
        let mut stdout = io::stdout().lock();
        stdout.write_all(&json)?;
        stdout.write_all(b"\n")?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_cfg(wikis: &[&str], allowed: Option<&[&str]>) -> MatcherConfig {
        let wiki_vec: Vec<String> = wikis.iter().map(|s| s.to_string()).collect();
        let allowed_set = allowed.map(|items| items.iter().map(|s| s.to_string()).collect());
        MatcherConfig::new(&wiki_vec, allowed_set)
    }

    #[test]
    fn test_percent_decode_and_malformed() {
        assert_eq!(
            percent_decode(b"%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD"),
            "Пушкин"
        );
        assert_eq!(percent_decode(b"100%_pure"), "100%_pure");
        assert_eq!(percent_decode(b"bad%ZZval"), "bad%ZZval");
        assert_eq!(percent_decode(b"plain_title"), "plain_title");
    }

    #[test]
    fn test_normalize_title_parity() {
        assert_eq!(normalize_title("The Raven"), "the raven");
        assert_eq!(normalize_title("  Ёлка!  "), "елка");
        // NFD 'e' + combining acute accent -> NFC 'é'
        assert_eq!(normalize_title("Café_é"), normalize_title("Cafe\u{0301} é"));
        assert_eq!(normalize_title("...***..."), "...***...");
        assert_eq!(normalize_title("«Зимнее__утро»"), "зимнее утро");
    }

    #[test]
    fn test_parse_chunk_filtering_and_rollup() {
        let cfg = test_cfg(
            &[
                "ru.wikisource",
                "ru.wikipedia",
                "en.wikisource",
                "en.wikipedia",
            ],
            Some(&[
                "евгений онегин",
                "пушкин, александр сергеевич",
                "александр сергеевич пушкин",
                "the raven",
                "don quixote",
            ]),
        );

        let data = [
            // Invalid access method before valid one must not poison row cache.
            "ru.wikisource Евгений_Онегин_(Пушкин) 1 spider 999 A999",
            "ru.wikisource Евгений_Онегин_(Пушкин) 1 desktop 100 A100",
            // Percent-encoded Russian subpage with zero row followed by valid mobile-web row.
            "ru.wikisource %D0%95%D0%B2%D0%B3%D0%B5%D0%BD%D0%B8%D0%B9_%D0%9E%D0%BD%D0%B5%D0%B3%D0%B8%D0%BD_(%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD)/%D0%93%D0%BB%D0%B0%D0%B2%D0%B0_1 2 desktop 0 A0",
            "ru.wikisource %D0%95%D0%B2%D0%B3%D0%B5%D0%BD%D0%B8%D0%B9_%D0%9E%D0%BD%D0%B5%D0%B3%D0%B8%D0%BD_(%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD)/%D0%93%D0%BB%D0%B0%D0%B2%D0%B0_1 2 mobile-web 250 A250",
            // Author namespace direct + subpage rollup.
            "ru.wikisource Автор:Александр_Сергеевич_Пушкин 3 desktop 80 A80",
            "ru.wikisource Автор:Александр_Сергеевич_Пушкин/Стихи 4 desktop 20 A20",
            // Bare unqualified book subpage must NOT roll up.
            "en.wikisource Don_Quixote/Chapter_1 9 desktop 5000 A5000",
            // Skip namespaces.
            "en.wikipedia Talk:The_Raven 10 desktop 400 A400",
            "ru.wikisource Обсуждение:Евгений_Онегин 11 desktop 500 A500",
            "en.wikipedia Special:Search 12 desktop 1000 A1000",
            // 5-column row format + disambiguated allowed title.
            "en.wikipedia The_Raven desktop 400 A400",
            "en.wikipedia The_Raven_(poem) 8 mobile-app 50 A50",
            // Unrelated wiki / title.
            "fr.wikipedia The_Raven 1 desktop 999 A999",
            "en.wikipedia Unrelated_(2026) 6 desktop 10000 A10000",
        ]
        .join("\n");

        let (views, lines, matched) = parse_chunk(data.as_bytes(), &cfg);
        assert_eq!(lines, 14);
        assert_eq!(matched, 6);
        assert_eq!(views["ru.wikisource"]["Евгений Онегин (Пушкин)"], 350);
        assert_eq!(
            views["ru.wikisource"]["Автор:Александр Сергеевич Пушкин"],
            100
        );
        assert!(!views.contains_key("en.wikisource"));
        assert!(!views.contains_key("ru.wikipedia"));
        assert_eq!(views["en.wikipedia"]["The Raven"], 400);
        assert_eq!(views["en.wikipedia"]["The Raven (poem)"], 50);
        assert!(!views["en.wikipedia"].contains_key("Unrelated (2026)"));
    }

    #[test]
    fn test_read_newline_aligned_chunk_keeps_lines_intact() {
        let input = b"line1\nline2-longer\nline3\n";
        let mut cursor = io::Cursor::new(&input[..]);
        let c1 = read_newline_aligned_chunk(&mut cursor, 8).unwrap();
        assert_eq!(c1, b"line1\nline2-longer\n");
        let c2 = read_newline_aligned_chunk(&mut cursor, 8).unwrap();
        assert_eq!(c2, b"line3\n");
        let c3 = read_newline_aligned_chunk(&mut cursor, 8).unwrap();
        assert!(c3.is_empty());
    }

    #[test]
    fn test_parse_chunk_unfiltered_skips_bad_cols_and_namespaces() {
        let cfg = test_cfg(&["de.wikipedia", "cs.wikipedia", "hu.wikipedia"], None);
        let data = [
            "de.wikipedia Spezial:Suche 1 desktop 100 A100",
            "cs.wikipedia Diskuse:Test 1 desktop 100 A100",
            "hu.wikipedia Szerkesztő:Valaki 1 desktop 100 A100",
            "de.wikipedia Goethe 1 desktop 42 A42",
            "de.wikipedia Too few cols",
            "de.wikipedia Goethe 1 desktop notanumber A0",
            "DE.WIKIPEDIA Goethe 1 mobile-web 8 A8",
        ]
        .join("\n");

        let (views, lines, matched) = parse_chunk(data.as_bytes(), &cfg);
        assert_eq!(lines, 7);
        assert_eq!(matched, 2);
        assert_eq!(views["de.wikipedia"]["Goethe"], 50);
        assert!(!views.contains_key("cs.wikipedia"));
        assert!(!views.contains_key("hu.wikipedia"));
    }

    #[test]
    fn test_early_stop_skips_later_wikis() {
        let cfg = MatcherConfig::with_early_stop(
            &["en.wikipedia".to_string(), "en.wikisource".to_string()],
            None,
            true,
        );
        let data = [
            "aa.wikipedia Skip 1 desktop 10 A10",
            "en.wikipedia Keats 1 desktop 120 A120",
            "en.wikisource Ode 1 mobile-web 45 A45",
            "ru.wikipedia ShouldNotStopMissing 1 desktop 999 A999",
        ]
        .join("\n");
        let progress = ProgressState::new("test".to_string(), None, Arc::new(AtomicU64::new(0)));
        let mut totals = HashMap::new();
        let stopped = process_reader(
            io::Cursor::new(data.as_bytes()),
            &cfg,
            &progress,
            &mut totals,
        )
        .unwrap();
        assert!(!stopped); // single chunk still filters strictly in parse_chunk
        assert_eq!(totals["en.wikipedia"]["Keats"], 120);
        assert_eq!(totals["en.wikisource"]["Ode"], 45);
        assert!(!totals.contains_key("ru.wikipedia"));

        // Verify chunk-level early stop triggers when a subsequent chunk starts past max_target_wiki.
        let pad = "aa.wikipedia Filler 1 desktop 1 A1\n".repeat(300_000);
        let combined = format!("{pad}en.wikisource Ode 1 desktop 55 A55\n");
        let mut after_en = Vec::new();
        after_en.extend_from_slice(combined.as_bytes());
        after_en.extend_from_slice(
            "ru.wikipedia Later 1 desktop 777 A777\n"
                .repeat(50_000)
                .as_bytes(),
        );
        let mut totals2 = HashMap::new();
        let dir = std::env::temp_dir().join(format!("pv_early_stop_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let stopped_filter =
            filter_reader_to_dir(io::Cursor::new(after_en.as_slice()), &cfg, &dir, &progress)
                .unwrap();
        assert!(stopped_filter);
        let _ = fs::remove_dir_all(&dir);
        let _ = process_reader(
            io::Cursor::new("ru.wikipedia Later 1 desktop 1 A1\n"),
            &cfg,
            &progress,
            &mut totals2,
        )
        .unwrap();
        assert!(totals2.is_empty());
    }

    #[test]
    fn test_filter_dump_dir_and_parity() {
        let dir = std::env::temp_dir().join(format!("pv_filter_dir_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let cfg = MatcherConfig::with_early_stop(
            &[
                "en.wikipedia".to_string(),
                "en.wikisource".to_string(),
                "ru.wikipedia".to_string(),
            ],
            None,
            true,
        );
        let data = [
            "aa.wikipedia Ignore 1 desktop 99 A99",
            "en.wikipedia Special:Search 1 desktop 500 A500",
            "en.wikipedia William_Shakespeare 1 desktop 100 A100",
            "en.wikipedia William_Shakespeare 1 mobile-web 50 A50",
            "en.wikisource Sonnet_18_(Shakespeare) 1 mobile-app 30 A30",
            "fr.wikipedia Ignored 1 desktop 200 A200",
            "ru.wikipedia Пушкин 1 desktop 80 A80",
            "zz.wikipedia Tail 1 desktop 400 A400",
        ]
        .join("\n");

        let progress = ProgressState::new("filter".to_string(), None, Arc::new(AtomicU64::new(0)));
        let stopped =
            filter_reader_to_dir(io::Cursor::new(data.as_bytes()), &cfg, &dir, &progress).unwrap();
        assert!(stopped);
        assert!(dir.join("en.txt.gz").is_file());
        assert!(dir.join("ru.txt.gz").is_file());

        // Re-aggregate the compact filtered dumps and confirm identical totals.
        let mut totals = HashMap::new();
        process_input(&dir.join("en.txt.gz"), &cfg, None, None, &mut totals, None).unwrap();
        process_input(&dir.join("ru.txt.gz"), &cfg, None, None, &mut totals, None).unwrap();
        assert_eq!(totals["en.wikipedia"]["William Shakespeare"], 150);
        assert_eq!(totals["en.wikisource"]["Sonnet 18 (Shakespeare)"], 30);
        assert!(!totals["en.wikipedia"].contains_key("Special:Search"));
        assert_eq!(totals["ru.wikipedia"]["Пушкин"], 80);

        let _ = fs::remove_dir_all(&dir);
    }
}
