use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{BufRead, BufReader, BufWriter, IsTerminal, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};
use flate2::Compression;
use flate2::read::MultiGzDecoder;
use flate2::write::GzEncoder;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use tar::Archive;

mod dedup;
mod filter;
mod html_parser;
mod lang;
mod schema;

use crate::dedup::{PoeTreeIndex, collapse_editions};
use crate::filter::{
    CandidateKind, FilterConfig, RejectReason, apply_pd_gate, build_parent_page_info_en,
    check_body_for_lang, classify_poem_candidate, en_category_pd_flags,
    extract_author_page_for_lang, has_en_poetry_category, immediate_parent_page,
    is_poetry_slice_category, norm_page_key, root_parent_page,
};
use crate::lang::WikisourceLang;
use crate::schema::{AuthorInfo, EnterpriseArticle, ParentPageInfo, ParsedPoem};

const WME_LOGIN_URL: &str = "https://auth.enterprise.wikimedia.com/v1/login";
const WME_SNAPSHOT_BASE_URL: &str = "https://api.enterprise.wikimedia.com/v2/snapshots";
const BATCH_SIZE: usize = 1024;

#[derive(Parser)]
#[command(
    name = "wikisource_extractor",
    about = "Extract public-domain poetry from Wikimedia Enterprise HTML snapshots into PoeTree-compatible JSON."
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Download a Wikimedia Enterprise HTML snapshot (monthly API or public 20250320 archive).
    Download {
        /// Wikisource language edition (ru or en).
        #[arg(long, value_enum, default_value_t = WikisourceLang::Ru)]
        lang: WikisourceLang,

        /// Output snapshot path (.tar.gz). Defaults to .wikisource/<snapshot>.tar.gz.
        #[arg(long)]
        output: Option<PathBuf>,

        /// Snapshot identifier for the Wikimedia Enterprise Snapshot API.
        #[arg(long)]
        snapshot: Option<String>,

        /// Wikimedia Enterprise username (or env WME_USERNAME).
        #[arg(long, env = "WME_USERNAME")]
        username: Option<String>,

        /// Wikimedia Enterprise password (or env WME_PASSWORD).
        #[arg(long, env = "WME_PASSWORD")]
        password: Option<String>,

        /// Wikimedia Enterprise JWT access token (or env WME_ACCESS_TOKEN).
        #[arg(long, env = "WME_ACCESS_TOKEN")]
        access_token: Option<String>,

        /// Download the zero-auth public 20250320 archive instead of calling the Enterprise API.
        #[arg(long)]
        archive: bool,
    },

    /// Extract public-domain poems from a snapshot (.tar.gz, .ndjson.gz, or .ndjson).
    Extract {
        /// Wikisource language edition (ru or en).
        #[arg(long, value_enum, default_value_t = WikisourceLang::Ru)]
        lang: WikisourceLang,

        /// Input snapshot file (.tar.gz, .ndjson.gz, or .ndjson).
        #[arg(long)]
        input: PathBuf,

        /// Output directory for ws_<page_id>.json files.
        #[arg(long)]
        output_dir: PathBuf,

        /// Optional path to PoeTree <lang>.zip or extracted .poetree/<lang>/ directory for dedup and author dates.
        #[arg(long, alias = "poetree-ru")]
        poetree: Option<PathBuf>,

        /// Optional path to offline author life-dates JSON snapshot (e.g. tool/wikisource_author_dates/en.json).
        #[arg(long)]
        author_dates: Option<PathBuf>,

        /// Public-domain cutoff for known author death year (inclusive).
        #[arg(long, default_value_t = 1955)]
        max_death_year: i32,

        /// Fallback PD cutoff for poem year when author death year is unknown (defaults: 1925 ru, 1895 en).
        #[arg(long)]
        max_undated_poem_year: Option<i32>,

        /// Include translated works (disabled by default due to separate translator copyrights).
        #[arg(long)]
        include_translations: bool,

        /// Optional path to write a compact gzipped NDJSON slice of authors and poetry records.
        #[arg(long)]
        slice_out: Option<PathBuf>,

        /// Optional path to write a JSON summary report.
        #[arg(long)]
        report: Option<PathBuf>,
    },

    /// Stream a Wikimedia Enterprise snapshot chunk-by-chunk (peak disk < 1 GB) and extract poems.
    ExtractEnterprise {
        /// Wikisource language edition (ru or en).
        #[arg(long, value_enum, default_value_t = WikisourceLang::Ru)]
        lang: WikisourceLang,

        /// Snapshot identifier for the Wikimedia Enterprise Snapshot API.
        #[arg(long)]
        snapshot: Option<String>,

        /// Wikimedia Enterprise username (or env WME_USERNAME).
        #[arg(long, env = "WME_USERNAME")]
        username: Option<String>,

        /// Wikimedia Enterprise password (or env WME_PASSWORD).
        #[arg(long, env = "WME_PASSWORD")]
        password: Option<String>,

        /// Wikimedia Enterprise JWT access token (or env WME_ACCESS_TOKEN).
        #[arg(long, env = "WME_ACCESS_TOKEN")]
        access_token: Option<String>,

        /// Output directory for ws_<page_id>.json files.
        #[arg(long)]
        output_dir: PathBuf,

        /// Optional path to PoeTree <lang>.zip or extracted .poetree/<lang>/ directory for dedup and author dates.
        #[arg(long, alias = "poetree-ru")]
        poetree: Option<PathBuf>,

        /// Optional path to offline author life-dates JSON snapshot (e.g. tool/wikisource_author_dates/en.json).
        #[arg(long)]
        author_dates: Option<PathBuf>,

        /// Public-domain cutoff for known author death year (inclusive).
        #[arg(long, default_value_t = 1955)]
        max_death_year: i32,

        /// Fallback PD cutoff for poem year when author death year is unknown (defaults: 1925 ru, 1895 en).
        #[arg(long)]
        max_undated_poem_year: Option<i32>,

        /// Include translated works (disabled by default due to separate translator copyrights).
        #[arg(long)]
        include_translations: bool,

        /// Optional path to write a compact gzipped NDJSON slice of authors and poetry records.
        #[arg(long)]
        slice_out: Option<PathBuf>,

        /// Optional path to write a JSON summary report.
        #[arg(long)]
        report: Option<PathBuf>,

        /// Optional path to write snapshot metadata JSON (lang, snapshot_date, date_modified, written).
        #[arg(long)]
        meta_out: Option<PathBuf>,

        /// Temporary directory holding one chunk archive at a time.
        #[arg(long, default_value = ".wikisource/tmp_chunks")]
        temp_dir: PathBuf,
    },
}

#[derive(Debug, Clone, Deserialize)]
struct SnapshotMetadata {
    date_modified: String,
    chunks: Vec<String>,
}

fn snapshot_date_from_modified(date_modified: &str) -> &str {
    if date_modified.len() >= 10 {
        &date_modified[..10]
    } else {
        date_modified
    }
}

#[derive(Debug, Default, Serialize)]
struct ExtractReport {
    lang: String,
    total_records: usize,
    slice_records: usize,
    authors_indexed: usize,
    parent_pages_indexed: usize,
    parsed_candidates: usize,
    rejected_by_reason: HashMap<String, usize>,
    pd_kept: usize,
    collapsed_editions: usize,
    dropped_long_s: usize,
    poetree_poems_indexed: usize,
    poetree_authors_indexed: usize,
    dropped_in_poetree: usize,
    written: usize,
    written_with_stanzas: usize,
    written_with_year: usize,
    stanza_rate_pct: f64,
    year_rate_pct: f64,
    top_added_authors: Vec<(String, usize)>,
    top_skipped_unknown_death_authors: Vec<(String, usize)>,
}

struct BatchResult {
    authors: Vec<(String, AuthorInfo)>,
    parents: Vec<(String, ParentPageInfo)>,
    poems: Vec<ParsedPoem>,
    rejects: HashMap<RejectReason, usize>,
    slice_indices: Vec<usize>,
    total: usize,
}

fn print_and_write_report(stats: &ExtractReport, report: Option<&Path>) -> Result<()> {
    println!(
        "Done [{}]: {} records scanned ({} saved to slice), {} authors indexed, {} parents indexed, {} PD poems kept, {} editions collapsed, {} long-s dropped, {} matched PoeTree, {} written ({:.1}% with stanzas, {:.1}% with year).",
        stats.lang,
        stats.total_records,
        stats.slice_records,
        stats.authors_indexed,
        stats.parent_pages_indexed,
        stats.pd_kept,
        stats.collapsed_editions,
        stats.dropped_long_s,
        stats.dropped_in_poetree,
        stats.written,
        stats.stanza_rate_pct,
        stats.year_rate_pct,
    );
    if let Some(report_path) = report {
        if let Some(parent) = report_path.parent()
            && !parent.as_os_str().is_empty()
        {
            fs::create_dir_all(parent)?;
        }
        let json = serde_json::to_string_pretty(stats)?;
        fs::write(report_path, json)
            .with_context(|| format!("Failed to write report {}", report_path.display()))?;
        println!("Report written to {}", report_path.display());
    }
    Ok(())
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    match cli.command {
        Commands::Download {
            lang,
            output,
            snapshot,
            username,
            password,
            access_token,
            archive,
        } => {
            let snap = snapshot.unwrap_or_else(|| lang.default_snapshot().to_string());
            let out = output.unwrap_or_else(|| PathBuf::from(format!(".wikisource/{snap}.tar.gz")));
            cmd_download(
                lang,
                &out,
                &snap,
                username.as_deref(),
                password.as_deref(),
                access_token.as_deref(),
                archive,
            )
        }
        Commands::Extract {
            lang,
            input,
            output_dir,
            poetree,
            author_dates,
            max_death_year,
            max_undated_poem_year,
            include_translations,
            slice_out,
            report,
        } => {
            let cfg = FilterConfig {
                lang,
                max_death_year,
                max_undated_poem_year: max_undated_poem_year
                    .unwrap_or_else(|| lang.default_max_undated_poem_year()),
                include_translations,
            };
            let stats = run_extract(
                &input,
                &output_dir,
                poetree.as_deref(),
                author_dates.as_deref(),
                slice_out.as_deref(),
                &cfg,
            )?;
            print_and_write_report(&stats, report.as_deref())
        }
        Commands::ExtractEnterprise {
            lang,
            snapshot,
            username,
            password,
            access_token,
            output_dir,
            poetree,
            author_dates,
            max_death_year,
            max_undated_poem_year,
            include_translations,
            slice_out,
            report,
            meta_out,
            temp_dir,
        } => {
            let snap = snapshot.unwrap_or_else(|| lang.default_snapshot().to_string());
            let cfg = FilterConfig {
                lang,
                max_death_year,
                max_undated_poem_year: max_undated_poem_year
                    .unwrap_or_else(|| lang.default_max_undated_poem_year()),
                include_translations,
            };
            let token = resolve_enterprise_token(
                username.as_deref(),
                password.as_deref(),
                access_token.as_deref(),
            )?;
            let (stats, meta) = cmd_extract_enterprise(
                &snap,
                &token,
                &output_dir,
                poetree.as_deref(),
                author_dates.as_deref(),
                slice_out.as_deref(),
                &temp_dir,
                &cfg,
            )?;
            print_and_write_report(&stats, report.as_deref())?;
            if let Some(meta_path) = meta_out {
                if let Some(parent) = meta_path.parent()
                    && !parent.as_os_str().is_empty()
                {
                    fs::create_dir_all(parent)?;
                }
                let meta_json = serde_json::json!({
                    "lang": lang.code(),
                    "snapshot": snap,
                    "snapshot_date": snapshot_date_from_modified(&meta.date_modified),
                    "date_modified": meta.date_modified,
                    "written": stats.written,
                    "poetree_poems_indexed": stats.poetree_poems_indexed,
                    "poetree_authors_indexed": stats.poetree_authors_indexed,
                    "chunks_count": meta.chunks.len(),
                });
                fs::write(&meta_path, serde_json::to_string_pretty(&meta_json)?)
                    .with_context(|| format!("Failed to write meta {}", meta_path.display()))?;
                println!("Metadata written to {}", meta_path.display());
            }
            Ok(())
        }
    }
}

fn resolve_enterprise_token(
    username: Option<&str>,
    password: Option<&str>,
    access_token: Option<&str>,
) -> Result<String> {
    if let Some(tok) = access_token.filter(|t| !t.trim().is_empty()) {
        return Ok(tok.trim().to_string());
    }
    let user = username
        .filter(|u| !u.trim().is_empty())
        .context("Missing Wikimedia Enterprise credentials: pass --access-token / WME_ACCESS_TOKEN or --username + --password (or use --archive)")?;
    let pass = password
        .filter(|p| !p.is_empty())
        .context("Missing Wikimedia Enterprise password: pass --password / WME_PASSWORD")?;
    login_enterprise(user, pass)
}

fn fetch_snapshot_metadata(snapshot: &str, token: &str) -> Result<SnapshotMetadata> {
    let url = format!("{WME_SNAPSHOT_BASE_URL}/{snapshot}");
    let mut child = Command::new("curl")
        .args(["-fsSL", "-K", "-", &url])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .context("Failed to spawn curl for snapshot metadata")?;

    if let Some(mut stdin) = child.stdin.take() {
        writeln!(stdin, "header = \"Authorization: Bearer {token}\"")
            .context("Failed to pass Authorization header to curl")?;
    }

    let out = child
        .wait_with_output()
        .context("Failed reading snapshot metadata response")?;
    if !out.status.success() {
        bail!(
            "Failed fetching snapshot metadata for '{snapshot}' (exit: {})",
            out.status
        );
    }

    serde_json::from_slice(&out.stdout).context("Invalid JSON in snapshot metadata response")
}

fn download_enterprise_url(url: &str, token: &str, part_path: &Path) -> Result<()> {
    // Pass Authorization header via curl config on stdin so the token never appears in argv.
    let mut child = Command::new("curl")
        .args(["-fL", "-C", "-", "-sS", "-K", "-", "-o"])
        .arg(part_path)
        .arg(url)
        .stdin(Stdio::piped())
        .spawn()
        .context("Failed to spawn curl")?;

    if let Some(mut stdin) = child.stdin.take() {
        writeln!(stdin, "header = \"Authorization: Bearer {token}\"")
            .context("Failed to pass Authorization header to curl")?;
    }

    let status = child.wait().context("Failed waiting for curl")?;
    if !status.success() {
        bail!("curl failed for {url} (exit: {status})");
    }
    Ok(())
}

fn open_slice_writer(slice_out: Option<&Path>) -> Result<Option<BufWriter<GzEncoder<File>>>> {
    let Some(slice_path) = slice_out else {
        return Ok(None);
    };
    if let Some(parent) = slice_path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent)
            .with_context(|| format!("Failed to create slice parent dir {}", parent.display()))?;
    }
    let f = File::create(slice_path)
        .with_context(|| format!("Failed to create slice file {}", slice_path.display()))?;
    Ok(Some(BufWriter::with_capacity(
        1024 * 1024,
        GzEncoder::new(f, Compression::fast()),
    )))
}

#[allow(clippy::too_many_arguments)]
fn cmd_extract_enterprise(
    snapshot: &str,
    token: &str,
    output_dir: &Path,
    poetree_ru: Option<&Path>,
    author_dates: Option<&Path>,
    slice_out: Option<&Path>,
    temp_dir: &Path,
    cfg: &FilterConfig,
) -> Result<(ExtractReport, SnapshotMetadata)> {
    let meta = fetch_snapshot_metadata(snapshot, token)?;
    if meta.chunks.is_empty() {
        bail!("Snapshot '{snapshot}' returned zero chunks");
    }
    eprintln!(
        "Snapshot '{snapshot}' modified {} ({} chunks)",
        meta.date_modified,
        meta.chunks.len()
    );

    fs::create_dir_all(temp_dir)
        .with_context(|| format!("Failed to create temp dir {}", temp_dir.display()))?;
    let mut slice_writer = open_slice_writer(slice_out)?;
    let mut slice_records = 0usize;
    let mut state = FileExtractState::default();
    let total_chunks = meta.chunks.len();

    for (idx, chunk_id) in meta.chunks.iter().enumerate() {
        let chunk_url = format!("{WME_SNAPSHOT_BASE_URL}/{snapshot}/chunks/{chunk_id}/download");
        let chunk_path = temp_dir.join(format!("{chunk_id}.tar.gz"));
        eprintln!(
            "[chunk {}/{}] Downloading {}...",
            idx + 1,
            total_chunks,
            chunk_id
        );

        let mut last_err = None;
        for attempt in 1..=3 {
            match download_enterprise_url(&chunk_url, token, &chunk_path) {
                Ok(()) => {
                    last_err = None;
                    break;
                }
                Err(err) => {
                    eprintln!("  retry {attempt}/3 for {chunk_id}: {err}");
                    last_err = Some(err);
                    std::thread::sleep(Duration::from_secs(3 * attempt));
                }
            }
        }
        if let Some(err) = last_err {
            let _ = fs::remove_file(&chunk_path);
            return Err(err);
        }

        let chunk_bytes = fs::metadata(&chunk_path).map(|m| m.len()).unwrap_or(0);
        let progress = ProgressTracker::new(chunk_bytes, false);
        let mut handle_batch = |batch: Vec<String>| -> Result<()> {
            let res = process_batch(&batch, cfg);
            progress.add_records(res.total, res.poems.len());
            if let Some(writer) = slice_writer.as_mut() {
                for sidx in &res.slice_indices {
                    let raw = &batch[*sidx];
                    writer.write_all(raw.as_bytes())?;
                    if !raw.ends_with('\n') {
                        writer.write_all(b"\n")?;
                    }
                    slice_records += 1;
                }
            }
            state.merge_batch(res);
            Ok(())
        };

        let parse_res = read_input_file_pipelined(&chunk_path, &progress, &mut handle_batch);
        let _ = fs::remove_file(&chunk_path);
        parse_res?;
        eprintln!(
            "[chunk {}/{}] Done: {} total records, {} candidates so far",
            idx + 1,
            total_chunks,
            state.total_records,
            state.candidates.len()
        );
    }

    if let Some(writer) = slice_writer.take() {
        let gz = writer
            .into_inner()
            .context("Failed flushing compact slice buffer")?;
        gz.finish().context("Failed finishing compact slice gzip")?;
    }
    let _ = fs::remove_dir(temp_dir);

    let stats = finalize_extraction(
        state,
        slice_records,
        output_dir,
        poetree_ru,
        author_dates,
        cfg,
    )?;
    Ok((stats, meta))
}

fn cmd_download(
    lang: WikisourceLang,
    output: &Path,
    snapshot: &str,
    username: Option<&str>,
    password: Option<&str>,
    access_token: Option<&str>,
    archive: bool,
) -> Result<()> {
    if let Some(parent) = output.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent)?;
    }

    let part_path = output.with_extension(format!(
        "{}.part",
        output
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("tar.gz")
    ));

    if archive {
        println!(
            "Downloading public 20250320 archive [{}] to {}...",
            lang.code(),
            output.display()
        );
        let status = Command::new("curl")
            .args(["-fL", "-C", "-", "--progress-bar", "-o"])
            .arg(&part_path)
            .arg(lang.archive_url())
            .status()
            .context("Failed to execute curl")?;
        if !status.success() {
            bail!("curl failed while downloading archive (exit: {status})");
        }
        fs::rename(&part_path, output)?;
        println!("Saved snapshot to {}", output.display());
        return Ok(());
    }

    let token = resolve_enterprise_token(username, password, access_token)?;
    let url = format!("{WME_SNAPSHOT_BASE_URL}/{snapshot}/download");
    println!(
        "Downloading Enterprise snapshot '{snapshot}' to {}...",
        output.display()
    );
    download_enterprise_url(&url, &token, &part_path)?;
    fs::rename(&part_path, output)?;
    println!("Saved snapshot to {}", output.display());
    Ok(())
}

fn login_enterprise(username: &str, password: &str) -> Result<String> {
    let payload = serde_json::json!({
        "username": username,
        "password": password,
    })
    .to_string();

    let mut child = Command::new("curl")
        .args([
            "-fsSL",
            "-X",
            "POST",
            "-H",
            "Content-Type: application/json",
            "--data-binary",
            "@-",
            WME_LOGIN_URL,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .context("Failed to spawn curl for Enterprise login")?;

    if let Some(mut stdin) = child.stdin.take() {
        stdin
            .write_all(payload.as_bytes())
            .context("Failed to send login payload to curl")?;
    }

    let out = child
        .wait_with_output()
        .context("Failed reading Enterprise login response")?;
    if !out.status.success() {
        bail!("Wikimedia Enterprise login failed (exit: {})", out.status);
    }

    let value: serde_json::Value =
        serde_json::from_slice(&out.stdout).context("Invalid JSON from Enterprise login")?;
    let token = value
        .get("access_token")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .context("Enterprise login response missing access_token")?;
    Ok(token.to_string())
}

struct CountingReader<R> {
    inner: R,
    bytes_read: Arc<AtomicU64>,
}

impl<R: Read> Read for CountingReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.inner.read(buf)?;
        if n > 0 {
            self.bytes_read.fetch_add(n as u64, Ordering::Relaxed);
        }
        Ok(n)
    }
}

struct ProgressTracker {
    total_bytes: u64,
    bytes_read: Arc<AtomicU64>,
    records_done: AtomicUsize,
    candidates_found: AtomicUsize,
    started: Instant,
    last_render: Mutex<Instant>,
    is_tty: bool,
    enabled: bool,
}

impl ProgressTracker {
    fn new(total_bytes: u64, enabled: bool) -> Self {
        let now = Instant::now();
        Self {
            total_bytes,
            bytes_read: Arc::new(AtomicU64::new(0)),
            records_done: AtomicUsize::new(0),
            candidates_found: AtomicUsize::new(0),
            started: now,
            last_render: Mutex::new(now - Duration::from_secs(10)),
            is_tty: std::io::stderr().is_terminal(),
            enabled,
        }
    }

    fn counting_reader(&self, file: File) -> CountingReader<File> {
        CountingReader {
            inner: file,
            bytes_read: Arc::clone(&self.bytes_read),
        }
    }

    fn add_records(&self, records: usize, candidates: usize) {
        self.records_done.fetch_add(records, Ordering::Relaxed);
        self.candidates_found
            .fetch_add(candidates, Ordering::Relaxed);
    }

    fn maybe_render(&self, force: bool) {
        if !self.enabled {
            return;
        }
        let interval = if self.is_tty {
            Duration::from_millis(250)
        } else {
            Duration::from_secs(2)
        };
        let Ok(mut last) = self.last_render.try_lock() else {
            return;
        };
        if !force && last.elapsed() < interval {
            return;
        }
        *last = Instant::now();
        drop(last);

        let read = self.bytes_read.load(Ordering::Relaxed);
        let recs = self.records_done.load(Ordering::Relaxed);
        let cands = self.candidates_found.load(Ordering::Relaxed);
        let elapsed = self.started.elapsed().as_secs_f64();

        let pct = if self.total_bytes > 0 {
            ((read as f64) * 100.0 / (self.total_bytes as f64)).min(100.0)
        } else {
            0.0
        };
        let read_mb = read as f64 / (1024.0 * 1024.0);
        let total_mb = self.total_bytes as f64 / (1024.0 * 1024.0);
        let speed_mb_s = if elapsed > 0.01 {
            read_mb / elapsed
        } else {
            0.0
        };
        let eta_str = if read > 0 && self.total_bytes > read && speed_mb_s > 0.01 {
            let rem_secs = ((self.total_bytes - read) as f64 / (1024.0 * 1024.0)) / speed_mb_s;
            let mins = (rem_secs / 60.0) as u64;
            let secs = (rem_secs % 60.0) as u64;
            format!("{mins:02}:{secs:02}")
        } else {
            "00:00".to_string()
        };

        let bar_width = 24usize;
        let filled = ((pct / 100.0) * (bar_width as f64)).round() as usize;
        let filled = filled.min(bar_width);
        let bar = format!("{}{}", "█".repeat(filled), "░".repeat(bar_width - filled));

        let mut stderr = std::io::stderr().lock();
        if self.is_tty {
            let _ = write!(
                stderr,
                "\r[{bar}] {pct:5.1}% | {read_mb:.0}/{total_mb:.0} MB | {speed_mb_s:.1} MB/s | ETA {eta_str} | {recs} rec ({cands} cand)"
            );
            if force {
                let _ = writeln!(stderr);
            }
            let _ = stderr.flush();
        } else {
            let _ = writeln!(
                stderr,
                "[{bar}] {pct:5.1}% | {read_mb:.0}/{total_mb:.0} MB | {speed_mb_s:.1} MB/s | ETA {eta_str} | {recs} rec ({cands} cand)"
            );
        }
    }

    fn finish(&self) {
        self.bytes_read.store(self.total_bytes, Ordering::Relaxed);
        self.maybe_render(true);
    }
}

#[derive(Default)]
struct FileExtractState {
    authors: HashMap<String, AuthorInfo>,
    parents: HashMap<String, ParentPageInfo>,
    candidates: Vec<ParsedPoem>,
    rejects: HashMap<RejectReason, usize>,
    total_records: usize,
}

fn merge_parent_info(existing: &mut ParentPageInfo, info: ParentPageInfo) {
    existing.is_poetry_collection |= info.is_poetry_collection;
    existing.is_rejected_parent |= info.is_rejected_parent;
    if existing.author_name.is_none() {
        existing.author_name = info.author_name;
    }
    if existing.inline_born.is_none() {
        existing.inline_born = info.inline_born;
    }
    if existing.inline_died.is_none() {
        existing.inline_died = info.inline_died;
    }
    if existing.year.is_none() {
        existing.year = info.year;
    }
    existing.is_explicit_pd_old |= info.is_explicit_pd_old;
    existing.has_us_only_pd |= info.has_us_only_pd;
}

impl FileExtractState {
    fn merge_batch(&mut self, res: BatchResult) {
        self.total_records += res.total;
        for (k, info) in res.authors {
            self.authors
                .entry(k)
                .and_modify(|existing| {
                    if existing.born.is_none() {
                        existing.born = info.born;
                    }
                    if existing.died.is_none() {
                        existing.died = info.died;
                    }
                    if existing.wikidata_id.is_none() {
                        existing.wikidata_id = info.wikidata_id.clone();
                    }
                })
                .or_insert(info);
        }
        for (k, info) in res.parents {
            self.parents
                .entry(k)
                .and_modify(|existing| merge_parent_info(existing, info.clone()))
                .or_insert(info);
        }
        self.candidates.extend(res.poems);
        for (r, c) in res.rejects {
            *self.rejects.entry(r).or_insert(0) += c;
        }
    }

    fn merge_from(&mut self, other: Self) {
        self.total_records += other.total_records;
        for (k, info) in other.authors {
            self.authors
                .entry(k)
                .and_modify(|existing| {
                    if existing.born.is_none() {
                        existing.born = info.born;
                    }
                    if existing.died.is_none() {
                        existing.died = info.died;
                    }
                    if existing.wikidata_id.is_none() {
                        existing.wikidata_id = info.wikidata_id.clone();
                    }
                })
                .or_insert(info);
        }
        for (k, info) in other.parents {
            self.parents
                .entry(k)
                .and_modify(|existing| merge_parent_info(existing, info.clone()))
                .or_insert(info);
        }
        self.candidates.extend(other.candidates);
        for (r, c) in other.rejects {
            *self.rejects.entry(r).or_insert(0) += c;
        }
    }
}

fn collect_input_files(input: &Path) -> Result<Vec<PathBuf>> {
    if !input.is_dir() {
        return Ok(vec![input.to_path_buf()]);
    }
    let mut files: Vec<PathBuf> = Vec::new();
    for entry in fs::read_dir(input)
        .with_context(|| format!("Failed to read input directory {}", input.display()))?
    {
        let path = entry?.path();
        if !path.is_file() {
            continue;
        }
        let lower = path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();
        if lower.ends_with(".ndjson")
            || lower.ends_with(".ndjson.gz")
            || lower.ends_with(".tar.gz")
            || lower.ends_with(".tgz")
        {
            files.push(path);
        }
    }
    files.sort();
    if files.is_empty() {
        bail!(
            "No .ndjson, .ndjson.gz, or .tar.gz files found in {}",
            input.display()
        );
    }
    Ok(files)
}

fn read_input_file(
    input_path: &Path,
    progress: &ProgressTracker,
    on_batch: &mut impl FnMut(Vec<String>) -> Result<()>,
) -> Result<()> {
    let name = input_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_lowercase();
    let file = File::open(input_path)
        .with_context(|| format!("Failed to open input {}", input_path.display()))?;
    let counting = progress.counting_reader(file);

    if name.ends_with(".tar.gz") || name.ends_with(".tgz") {
        let gz = MultiGzDecoder::new(BufReader::with_capacity(1024 * 1024, counting));
        let mut archive = Archive::new(gz);
        for entry in archive.entries().context("Failed reading tar entries")? {
            let entry = entry?;
            let path = entry.path()?;
            let is_ndjson = path
                .extension()
                .and_then(|s| s.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("ndjson"));
            if !is_ndjson {
                continue;
            }
            read_ndjson_stream(entry, on_batch)?;
        }
    } else if name.ends_with(".gz") {
        let gz = MultiGzDecoder::new(BufReader::with_capacity(1024 * 1024, counting));
        read_ndjson_stream(gz, on_batch)?;
    } else {
        read_ndjson_stream(counting, on_batch)?;
    }
    Ok(())
}

fn read_input_file_pipelined(
    input_path: &Path,
    progress: &ProgressTracker,
    on_batch: &mut impl FnMut(Vec<String>) -> Result<()>,
) -> Result<()> {
    let (tx, rx) = mpsc::sync_channel::<Vec<String>>(4);
    std::thread::scope(|scope| {
        let producer = scope.spawn(move || -> Result<()> {
            let mut send_batch = |batch: Vec<String>| -> Result<()> {
                // Receiver may have stopped early on consumer error.
                let _ = tx.send(batch);
                Ok(())
            };
            read_input_file(input_path, progress, &mut send_batch)
        });

        let mut consumer_err: Option<anyhow::Error> = None;
        for batch in rx {
            if let Err(err) = on_batch(batch) {
                consumer_err = Some(err);
                break;
            }
        }

        let producer_res = producer
            .join()
            .map_err(|_| anyhow::anyhow!("Reader thread panicked"))?;
        if let Some(err) = consumer_err {
            return Err(err);
        }
        producer_res
    })
}

fn run_extract(
    input: &Path,
    output_dir: &Path,
    poetree_ru: Option<&Path>,
    author_dates: Option<&Path>,
    slice_out: Option<&Path>,
    cfg: &FilterConfig,
) -> Result<ExtractReport> {
    let files = collect_input_files(input)?;
    let total_bytes: u64 = files
        .iter()
        .filter_map(|p| fs::metadata(p).ok().map(|m| m.len()))
        .sum();
    let progress = ProgressTracker::new(total_bytes, !cfg!(test));

    let mut slice_records = 0usize;
    let mut state = FileExtractState::default();

    if files.len() > 1 && slice_out.is_none() {
        let results: Result<Vec<FileExtractState>> = files
            .par_iter()
            .map(|file_path| {
                let mut local = FileExtractState::default();
                let mut on_batch = |batch: Vec<String>| -> Result<()> {
                    let res = process_batch(&batch, cfg);
                    progress.add_records(res.total, res.poems.len());
                    local.merge_batch(res);
                    progress.maybe_render(false);
                    Ok(())
                };
                read_input_file(file_path, &progress, &mut on_batch)?;
                Ok(local)
            })
            .collect();
        for local in results? {
            state.merge_from(local);
        }
    } else {
        let mut slice_writer = open_slice_writer(slice_out)?;

        let mut handle_batch = |batch: Vec<String>| -> Result<()> {
            let res = process_batch(&batch, cfg);
            progress.add_records(res.total, res.poems.len());
            if let Some(writer) = slice_writer.as_mut() {
                for idx in &res.slice_indices {
                    let raw = &batch[*idx];
                    writer.write_all(raw.as_bytes())?;
                    if !raw.ends_with('\n') {
                        writer.write_all(b"\n")?;
                    }
                    slice_records += 1;
                }
            }
            state.merge_batch(res);
            progress.maybe_render(false);
            Ok(())
        };

        for file_path in &files {
            read_input_file_pipelined(file_path, &progress, &mut handle_batch)?;
        }

        if let Some(writer) = slice_writer.take() {
            let gz = writer
                .into_inner()
                .context("Failed flushing compact slice buffer")?;
            gz.finish().context("Failed finishing compact slice gzip")?;
        }
    }

    progress.finish();
    finalize_extraction(
        state,
        slice_records,
        output_dir,
        poetree_ru,
        author_dates,
        cfg,
    )
}

#[derive(Deserialize)]
struct AuthorDateEntry {
    #[serde(default)]
    born: Option<i32>,
    #[serde(default)]
    died: Option<i32>,
    #[serde(default)]
    wiki: Option<String>,
}

fn load_author_dates(path: &Path) -> Result<HashMap<String, AuthorInfo>> {
    let raw = fs::read_to_string(path)
        .with_context(|| format!("Failed to read author-dates file {}", path.display()))?;
    let map: HashMap<String, AuthorDateEntry> = serde_json::from_str(&raw)
        .with_context(|| format!("Invalid JSON in author-dates file {}", path.display()))?;
    let mut out = HashMap::with_capacity(map.len());
    for (name, entry) in map {
        let key = filter::norm_author_key(&name);
        if key.is_empty() {
            continue;
        }
        out.insert(
            key,
            AuthorInfo {
                born: entry.born,
                died: entry.died,
                wikidata_id: entry.wiki.filter(|s| !s.trim().is_empty()),
            },
        );
    }
    Ok(out)
}

fn finalize_extraction(
    state: FileExtractState,
    slice_records: usize,
    output_dir: &Path,
    poetree_path: Option<&Path>,
    author_dates_path: Option<&Path>,
    cfg: &FilterConfig,
) -> Result<ExtractReport> {
    let FileExtractState {
        mut authors,
        parents,
        candidates,
        mut rejects,
        total_records,
    } = state;

    let parsed_candidates = candidates.len();
    let parent_pages_indexed = parents.len();

    // Pass 1.5 (English): resolve parent collection pages for subpages, inherit
    // missing author/year/PD-old metadata, and drop deferred candidates without
    // a poetry collection parent (or whose parent is rejected as drama/translation).
    let mut resolved_candidates: Vec<ParsedPoem> = Vec::with_capacity(candidates.len());
    for mut poem in candidates {
        if cfg.lang == WikisourceLang::En && poem.page_name.contains('/') {
            let imm_info = immediate_parent_page(&poem.page_name)
                .map(norm_page_key)
                .and_then(|k| parents.get(&k));
            let root_info = root_parent_page(&poem.page_name)
                .map(norm_page_key)
                .and_then(|k| parents.get(&k));

            if imm_info.is_some_and(|p| p.is_rejected_parent)
                || root_info.is_some_and(|p| p.is_rejected_parent)
            {
                *rejects.entry(RejectReason::NotPoetryParent).or_insert(0) += 1;
                continue;
            }

            let has_poetry_parent = imm_info.is_some_and(|p| p.is_poetry_collection)
                || root_info.is_some_and(|p| p.is_poetry_collection);
            if poem.needs_parent_poetry_check && !has_poetry_parent {
                *rejects.entry(RejectReason::NotPoetryParent).or_insert(0) += 1;
                continue;
            }

            for info in [imm_info, root_info].into_iter().flatten() {
                let mut inherited_author = false;
                if poem.author_name.is_empty()
                    && let Some(a) = &info.author_name
                {
                    poem.author_name = a.clone();
                    inherited_author = true;
                }
                let same_author = !filter::is_anonymous_author(&poem.author_name)
                    && (inherited_author
                        || info.author_name.as_deref().is_some_and(|pa| {
                            filter::norm_author_key(pa)
                                == filter::norm_author_key(&poem.author_name)
                        }));
                if same_author {
                    if poem.inline_born.is_none() {
                        poem.inline_born = info.inline_born;
                    }
                    if poem.inline_died.is_none() {
                        poem.inline_died = info.inline_died;
                    }
                    if poem.year_created.is_none() {
                        poem.year_created = info.year;
                    }
                }
                if poem.pd_year.is_none() {
                    poem.pd_year = info.year;
                }
                poem.is_explicit_pd_old |= info.is_explicit_pd_old;
                poem.has_us_only_pd |= info.has_us_only_pd;
            }
        }

        if poem.author_name.trim().is_empty() || poem.title.trim().is_empty() {
            *rejects
                .entry(RejectReason::NoHtmlOrParseFailed)
                .or_insert(0) += 1;
            continue;
        }
        resolved_candidates.push(poem);
    }

    if cfg.lang == WikisourceLang::En {
        let mut child_counts: HashMap<String, usize> = HashMap::new();
        for poem in &resolved_candidates {
            let mut prefix_end = poem.page_name.len();
            while let Some(slash_idx) = poem.page_name[..prefix_end].rfind('/') {
                let ancestor = poem.page_name[..slash_idx].trim();
                if !ancestor.is_empty() {
                    *child_counts.entry(norm_page_key(ancestor)).or_insert(0) += 1;
                }
                prefix_end = slash_idx;
            }
        }
        resolved_candidates.retain(|poem| {
            let key = norm_page_key(&poem.page_name);
            let is_container = child_counts.get(&key).copied().unwrap_or(0) >= 2;
            if is_container {
                *rejects.entry(RejectReason::TableOfContents).or_insert(0) += 1;
                false
            } else {
                true
            }
        });
    }

    // Backfill unambiguous inline life dates per author (Wikisource author pages
    // live in namespace 102, which is not included in namespace 0 dumps).
    // Any conflicting death year across poems marks the author as ambiguous
    // (`None`) so homonymous authors are never cross-propagated.
    let mut inline_deaths: HashMap<String, Option<i32>> = HashMap::new();
    let mut inline_borns: HashMap<String, Option<i32>> = HashMap::new();
    for poem in &resolved_candidates {
        if filter::is_anonymous_author(&poem.author_name) {
            continue;
        }
        if let (Some(b), Some(d)) = (poem.inline_born, poem.inline_died)
            && b > d
        {
            continue;
        }
        let key = filter::norm_author_key(&poem.author_name);
        if key.is_empty() {
            continue;
        }
        if let Some(died) = poem.inline_died {
            inline_deaths
                .entry(key.clone())
                .and_modify(|existing| {
                    if *existing != Some(died) {
                        *existing = None;
                    }
                })
                .or_insert(Some(died));
        }
        if let Some(born) = poem.inline_born {
            inline_borns
                .entry(key)
                .and_modify(|existing| {
                    if *existing != Some(born) {
                        *existing = None;
                    }
                })
                .or_insert(Some(born));
        }
    }
    for (key, died_opt) in inline_deaths {
        if let Some(died) = died_opt {
            let born = inline_borns.get(&key).copied().flatten();
            authors.entry(key).or_insert(AuthorInfo {
                born,
                died: Some(died),
                wikidata_id: None,
            });
        }
    }

    // Backfill unambiguous base author keys from disambiguated author pages
    // (e.g. "william shakespeare (1564-1616)" -> "william shakespeare"), while
    // leaving conflicting homonymous authors untouched.
    let mut disambig_backfill: HashMap<String, Option<AuthorInfo>> = HashMap::new();
    for (key, info) in &authors {
        let Some(died) = info.died else { continue };
        let Some(base) = filter::strip_author_disambiguator(key) else {
            continue;
        };
        disambig_backfill
            .entry(base)
            .and_modify(|existing| {
                if let Some(prev) = existing
                    && prev.died != Some(died)
                {
                    *existing = None;
                }
            })
            .or_insert_with(|| Some(info.clone()));
    }
    for (base, info_opt) in disambig_backfill {
        if let Some(info) = info_opt {
            authors
                .entry(base)
                .and_modify(|existing| {
                    if existing.died.is_none() {
                        existing.died = info.died;
                    }
                    if existing.born.is_none() {
                        existing.born = info.born;
                    }
                    if existing.wikidata_id.is_none() {
                        existing.wikidata_id = info.wikidata_id.clone();
                    }
                })
                .or_insert(info);
        }
    }

    // Load PoeTree index before the PD gate so we can reuse authoritative author
    // birth/death years from PoeTree without making external network requests.
    let pt_index = if let Some(pt_path) = poetree_path {
        Some(PoeTreeIndex::load(pt_path)?)
    } else {
        None
    };
    let poetree_poems_indexed = pt_index.as_ref().map_or(0, |idx| idx.poems_indexed);
    let poetree_authors_indexed = pt_index.as_ref().map_or(0, |idx| idx.authors.len());

    if let Some(idx) = &pt_index {
        for (key, pt_info) in &idx.authors {
            authors
                .entry(key.clone())
                .and_modify(|existing| {
                    if existing.died.is_none() {
                        existing.died = pt_info.died;
                    }
                    if existing.born.is_none() {
                        existing.born = pt_info.born;
                    }
                    if existing.wikidata_id.is_none() {
                        existing.wikidata_id = pt_info.wikidata_id.clone();
                    }
                })
                .or_insert_with(|| pt_info.clone());
        }
    }

    if let Some(ad_path) = author_dates_path {
        let extra = load_author_dates(ad_path)?;
        for (key, ad_info) in extra {
            authors
                .entry(key)
                .and_modify(|existing| {
                    if existing.died.is_none() {
                        existing.died = ad_info.died;
                    }
                    if existing.born.is_none() {
                        existing.born = ad_info.born;
                    }
                    if existing.wikidata_id.is_none() {
                        existing.wikidata_id = ad_info.wikidata_id.clone();
                    }
                })
                .or_insert(ad_info);
        }
    }

    // Pass 2: Apply strict global PD death-year gate after every author source is merged.
    let mut pd_poems: Vec<ParsedPoem> = Vec::with_capacity(resolved_candidates.len());
    let mut skipped_unknown_death: HashMap<String, usize> = HashMap::new();
    for mut poem in resolved_candidates {
        match apply_pd_gate(&mut poem, &authors, cfg) {
            Ok(()) => pd_poems.push(poem),
            Err(reason) => {
                *rejects.entry(reason).or_insert(0) += 1;
                if matches!(
                    reason,
                    RejectReason::UnknownDeathAfterCutoff | RejectReason::UnknownDeathNoYear
                ) {
                    *skipped_unknown_death.entry(poem.author_name).or_insert(0) += 1;
                }
            }
        }
    }
    let pd_kept = pd_poems.len();

    // Level 1: Internal Wikisource edition collapsing (prefers modern spelling over long-s).
    let (winners, collapsed_editions) = collapse_editions(pd_poems);

    // Filter out surviving archaic long-s editions after collapsing so modern editions win first.
    let mut dropped_long_s = 0usize;
    let modern_winners: Vec<ParsedPoem> = if cfg.lang == WikisourceLang::En {
        let mut kept = Vec::with_capacity(winners.len());
        for poem in winners {
            if poem.has_long_s {
                dropped_long_s += 1;
                *rejects.entry(RejectReason::ArchaicLongS).or_insert(0) += 1;
            } else {
                kept.push(poem);
            }
        }
        kept
    } else {
        winners
    };

    // Level 2: Cross-corpus deduplication against PoeTree.
    let mut dropped_in_poetree = 0usize;
    let final_poems: Vec<ParsedPoem> = if let Some(idx) = &pt_index {
        let mut kept = Vec::with_capacity(modern_winners.len());
        for poem in modern_winners {
            if idx.matches_text(&poem.body_text()) {
                dropped_in_poetree += 1;
            } else {
                kept.push(poem);
            }
        }
        kept
    } else {
        modern_winners
    };

    // Write deterministic PoeTree-compatible JSON files.
    fs::create_dir_all(output_dir)
        .with_context(|| format!("Failed to create output dir {}", output_dir.display()))?;

    let mut written_with_stanzas = 0usize;
    let mut written_with_year = 0usize;
    let mut added_by_author: HashMap<String, usize> = HashMap::new();

    for poem in final_poems {
        if poem.stanzas.len() > 1 {
            written_with_stanzas += 1;
        }
        if poem.year_created.is_some() {
            written_with_year += 1;
        }
        *added_by_author.entry(poem.author_name.clone()).or_insert(0) += 1;

        let out_path = output_dir.join(format!("ws_{}.json", poem.identifier));
        let output = poem.into_output();
        let bytes = serde_json::to_vec(&output)?;
        fs::write(&out_path, bytes)
            .with_context(|| format!("Failed to write {}", out_path.display()))?;
    }

    let written = added_by_author.values().sum::<usize>();
    let stanza_rate_pct = if written == 0 {
        0.0
    } else {
        (written_with_stanzas as f64) * 100.0 / (written as f64)
    };
    let year_rate_pct = if written == 0 {
        0.0
    } else {
        (written_with_year as f64) * 100.0 / (written as f64)
    };

    let mut top_added_authors: Vec<(String, usize)> = added_by_author.into_iter().collect();
    top_added_authors.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    top_added_authors.truncate(50);

    let mut top_skipped_unknown_death_authors: Vec<(String, usize)> =
        skipped_unknown_death.into_iter().collect();
    top_skipped_unknown_death_authors.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    top_skipped_unknown_death_authors.truncate(50);

    let rejected_by_reason = rejects
        .into_iter()
        .map(|(r, c)| (r.as_str().to_string(), c))
        .collect();

    Ok(ExtractReport {
        lang: cfg.lang.code().to_string(),
        total_records,
        slice_records,
        authors_indexed: authors.len(),
        parent_pages_indexed,
        parsed_candidates,
        rejected_by_reason,
        pd_kept,
        collapsed_editions,
        dropped_long_s,
        poetree_poems_indexed,
        poetree_authors_indexed,
        dropped_in_poetree,
        written,
        written_with_stanzas,
        written_with_year,
        stanza_rate_pct,
        year_rate_pct,
        top_added_authors,
        top_skipped_unknown_death_authors,
    })
}

fn read_ndjson_stream<R: Read>(
    reader: R,
    on_batch: &mut impl FnMut(Vec<String>) -> Result<()>,
) -> Result<()> {
    let mut buf_reader = BufReader::with_capacity(1024 * 1024, reader);
    let mut batch = Vec::with_capacity(BATCH_SIZE);
    let mut line = String::new();
    loop {
        line.clear();
        let n = buf_reader.read_line(&mut line)?;
        if n == 0 {
            break;
        }
        if line.trim().is_empty() {
            continue;
        }
        batch.push(std::mem::take(&mut line));
        if batch.len() >= BATCH_SIZE {
            on_batch(std::mem::replace(
                &mut batch,
                Vec::with_capacity(BATCH_SIZE),
            ))?;
        }
    }
    if !batch.is_empty() {
        on_batch(batch)?;
    }
    Ok(())
}

type LineResult = (
    Option<(String, AuthorInfo)>,
    Option<(String, ParentPageInfo)>,
    Result<ParsedPoem, RejectReason>,
    bool,
);

fn process_batch(lines: &[String], cfg: &FilterConfig) -> BatchResult {
    let items: Vec<LineResult> = lines.par_iter().map(|raw| process_line(raw, cfg)).collect();

    let mut result = BatchResult {
        authors: Vec::new(),
        parents: Vec::new(),
        poems: Vec::new(),
        rejects: HashMap::new(),
        slice_indices: Vec::new(),
        total: lines.len(),
    };

    for (idx, (author_opt, parent_opt, poem_res, keep_in_slice)) in items.into_iter().enumerate() {
        if keep_in_slice {
            result.slice_indices.push(idx);
        }
        if let Some(a) = author_opt {
            result.authors.push(a);
        }
        if let Some(p) = parent_opt {
            result.parents.push(p);
        }
        match poem_res {
            Ok(p) => result.poems.push(p),
            Err(r) => *result.rejects.entry(r).or_insert(0) += 1,
        }
    }
    result
}

fn process_line(raw: &str, cfg: &FilterConfig) -> LineResult {
    let Ok(article) = serde_json::from_str::<EnterpriseArticle>(raw) else {
        return (None, None, Err(RejectReason::NoHtmlOrParseFailed), false);
    };

    let author_opt = extract_author_page_for_lang(&article, cfg.lang);
    let keep_in_slice = author_opt.is_some()
        || article
            .categories
            .iter()
            .any(|c| is_poetry_slice_category(&c.name, cfg.lang));

    let cats: Vec<String> = article.categories.iter().map(|c| c.name.clone()).collect();

    // For English, index potential parent collection pages (poetry collections or
    // hard-rejected parents such as plays/translations/Old-or-Middle English).
    let parent_opt = if cfg.lang == WikisourceLang::En {
        let is_rejected =
            filter::check_en_hard_reject(&article, cfg.include_translations).is_some();
        let is_poetry_cat = has_en_poetry_category(&cats);
        if is_poetry_cat {
            let body = article.article_body.as_ref();
            let meta = html_parser::extract_header_meta_en(
                body.and_then(|b| b.html.as_deref()),
                body.and_then(|b| b.wikitext.as_deref()),
                &cats,
            );
            build_parent_page_info_en(
                &article,
                &cats,
                cfg.include_translations,
                meta.author_name,
                meta.inline_born,
                meta.inline_died,
                meta.year,
            )
        } else if is_rejected {
            build_parent_page_info_en(
                &article,
                &cats,
                cfg.include_translations,
                None,
                None,
                None,
                None,
            )
        } else if !article.name.contains('/') {
            let (is_pd_old, is_us_only) = en_category_pd_flags(&cats);
            let wt = article
                .article_body
                .as_ref()
                .and_then(|b| b.wikitext.as_deref());
            let has_year_cat = cats.iter().any(|c| {
                let b = c.strip_prefix("Category:").unwrap_or(c);
                b.ends_with(" works") || b.ends_with(" poems") || b.ends_with(" poetry")
            });
            if is_pd_old || is_us_only || has_year_cat || wt.is_some() {
                let meta = html_parser::extract_header_meta_en(None, wt, &cats);
                build_parent_page_info_en(
                    &article,
                    &cats,
                    cfg.include_translations,
                    meta.author_name,
                    meta.inline_born,
                    meta.inline_died,
                    meta.year,
                )
            } else {
                None
            }
        } else {
            None
        }
    } else {
        None
    };

    let candidate_kind = match classify_poem_candidate(&article, cfg) {
        Ok(kind) => kind,
        Err(reason) => return (author_opt, parent_opt, Err(reason), keep_in_slice),
    };

    let Some(body) = article.article_body.as_ref() else {
        return (
            author_opt,
            parent_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };
    let Some(html) = body.html.as_deref() else {
        return (
            author_opt,
            parent_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };

    if candidate_kind == CandidateKind::NeedsParentCheck && !html_parser::has_poem_markup(html) {
        return (
            author_opt,
            parent_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    }

    let Some(extracted) = html_parser::extract_from_article_for_lang(
        &article.name,
        html,
        body.wikitext.as_deref(),
        &cats,
        cfg.lang,
    ) else {
        return (
            author_opt,
            parent_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };

    if cfg.lang == WikisourceLang::En && !cfg.include_translations && extracted.is_translation {
        return (
            author_opt,
            parent_opt,
            Err(RejectReason::Translation),
            keep_in_slice,
        );
    }

    let line_count: usize = extracted.stanzas.iter().map(Vec::len).sum();
    let body_text = extracted
        .stanzas
        .iter()
        .map(|s| s.join("\n"))
        .collect::<Vec<_>>()
        .join("\n\n");

    if let Err(reason) = check_body_for_lang(&body_text, line_count, cfg.lang) {
        return (author_opt, parent_opt, Err(reason), keep_in_slice);
    }

    let has_yo_tag = cfg.lang == WikisourceLang::Ru && article.name.contains("ВТ:Ё");
    let (is_explicit_pd_old, has_us_only_pd) = if cfg.lang == WikisourceLang::En {
        en_category_pd_flags(&cats)
    } else {
        (false, false)
    };
    let has_long_s = cfg.lang == WikisourceLang::En && body_text.contains('ſ');

    (
        author_opt,
        parent_opt,
        Ok(ParsedPoem {
            identifier: article.identifier,
            page_name: article.name,
            url: article.url,
            title: extracted.title,
            author_name: extracted.author_name,
            inline_born: extracted.inline_born,
            inline_died: extracted.inline_died,
            resolved_born: None,
            resolved_died: None,
            wikidata_id: None,
            year_created: extracted.year_created,
            pd_year: extracted.pd_year,
            quality: extracted.quality,
            stanzas: extracted.stanzas,
            has_yo_tag,
            alt_titles: Vec::new(),
            is_explicit_pd_old,
            has_us_only_pd,
            has_long_s,
            needs_parent_poetry_check: candidate_kind == CandidateKind::NeedsParentCheck,
        }),
        keep_in_slice,
    )
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use flate2::Compression;
    use flate2::write::GzEncoder;

    use super::*;
    use crate::filter::{check_body, check_poem_candidate};
    use crate::schema::{ArticleBody, EntityRef, NamedRef};

    fn make_article_json(
        id: i64,
        name: &str,
        cats: &[&str],
        templates: &[&str],
        html: &str,
        wikitext: Option<&str>,
        wiki_id: Option<&str>,
    ) -> String {
        let mut obj = serde_json::json!({
            "name": name,
            "identifier": id,
            "url": format!("https://ru.wikisource.org/wiki/{}", name.replace(' ', "_")),
            "categories": cats.iter().map(|c| serde_json::json!({"name": c})).collect::<Vec<_>>(),
            "templates": templates.iter().map(|t| serde_json::json!({"name": t})).collect::<Vec<_>>(),
            "article_body": {
                "html": html,
                "wikitext": wikitext,
            }
        });
        if let Some(q) = wiki_id {
            obj["main_entity"] = serde_json::json!({"identifier": q});
        }
        obj.to_string()
    }

    #[test]
    fn parses_esenin_parsoid_html_with_stanzas_and_year() {
        let html = r#"
        <html><body>
          <table id="title_line" class="headertemplate notheme ws-noexport">
            <tr>
              <td class="header_author_text"><span id="ws-author">автор <a href="./Есенин">Сергей Александрович Есенин</a></span></td>
              <td class="header_title_text"><span id="ws-title">Письмо матери</span></td>
            </tr>
          </table>
          <table class="header_notes ws-noexport"><tr><td>
            Дата создания: <span id="ws-created">1924</span>
          </td></tr></table>
          <div class="poem" typeof="mw:Extension/poem">
            <p>Ты жива еще, моя старушка?<br/>
            Жив и я. Привет тебе, привет!<br/>
            Пусть струится над твоей избушкой<br/>
            Тот вечерний несказанный свет.</p>
            <p>Пишут мне, что ты, тая тревогу,<br/>
            Загрустила шибко обо мне,<br/>
            Что ты часто ходишь на дорогу<br/>
            В старомодном ветхом шушуне.</p>
          </div>
        </body></html>
        "#;
        let parsed = html_parser::extract_from_article(
            "Письмо матери (Есенин)",
            html,
            Some("{{Отексте|АВТОР=[[Сергей Александрович Есенин]] (1895—1925)|ДАТАСОЗДАНИЯ=1924}}"),
            &["Категория:Русская поэзия".into(), "Категория:75%".into()],
        )
        .unwrap();

        assert_eq!(parsed.title, "Письмо матери");
        assert_eq!(parsed.author_name, "Сергей Александрович Есенин");
        assert_eq!(parsed.inline_born, Some(1895));
        assert_eq!(parsed.inline_died, Some(1925));
        assert_eq!(parsed.year_created, Some(1924));
        assert_eq!(parsed.quality, 75);
        assert_eq!(parsed.stanzas.len(), 2);
        assert_eq!(parsed.stanzas[0].len(), 4);
        assert_eq!(parsed.stanzas[1].len(), 4);
        assert_eq!(parsed.stanzas[0][0], "Ты жива еще, моя старушка?");
    }

    #[test]
    fn strips_polonsky_pagenumber_poem_title_and_references() {
        let html = r#"
        <html><body>
          <span id="ws-author"><a href="./Полонский">Яков Петрович Полонский</a></span>
          <span id="ws-title">Н. А. Грибоедова</span>
          <div class="prp-pages-output">
            <div class="poem">
              <div class="poem-title">Н. А. Грибоедова</div>
              <div class="title">Н. А. Грибоедова</div>
              <div class="poem-section">I.</div>
              <p>Не князь, красавец <span class="noprint ws-noexport pagenumber" id="272">272</span>молодой,<br/>
              Внук иверских царей,<sup class="reference">[1]</sup><br/>
              Был сокровенною мечтой<br/>
              Её недолгою порой.</p>
            </div>
            <div class="poem">
              <p>Вторая строфа&nbsp;пришла сюда<br/>
              И тихо&mdash;встала рядом.</p>
            </div>
          </div>
        </body></html>
        "#;
        let parsed = html_parser::extract_from_article(
            "Н. А. Грибоедова (Полонский)",
            html,
            None,
            &["Категория:Русская поэзия".into()],
        )
        .unwrap();

        let body = parsed
            .stanzas
            .iter()
            .map(|s| s.join("\n"))
            .collect::<Vec<_>>()
            .join("\n\n");
        assert!(!body.contains("272"));
        assert!(!body.contains("[1]"));
        assert!(!body.contains("Н. А. Грибоедова"));
        assert!(body.contains("Не князь, красавец молодой,"));
        assert!(body.contains("Вторая строфа пришла сюда"));
        assert!(body.contains("И тихо—встала рядом."));
        assert!(parsed.stanzas.len() >= 2);
    }

    #[test]
    fn rejects_balmont_revision_hub_do_and_translations() {
        let cfg = FilterConfig::default();

        let hub = EnterpriseArticle {
            name: "За взгляд (Бальмонт)".into(),
            identifier: 1,
            url: None,
            main_entity: None,
            categories: vec![
                NamedRef {
                    name: "Категория:Русская поэзия".into(),
                },
                NamedRef {
                    name: "Категория:Списки редакций".into(),
                },
            ],
            templates: vec![],
            article_body: None,
        };
        assert_eq!(
            check_poem_candidate(&hub, &cfg),
            Err(RejectReason::RevisionHub)
        );

        let pre_rev = EnterpriseArticle {
            name: "За взгляд (Бальмонт)/ДО".into(),
            identifier: 2,
            url: None,
            main_entity: None,
            categories: vec![NamedRef {
                name: "Категория:Русская поэзия".into(),
            }],
            templates: vec![],
            article_body: None,
        };
        assert_eq!(
            check_poem_candidate(&pre_rev, &cfg),
            Err(RejectReason::Pre1918Title)
        );

        let tr = EnterpriseArticle {
            name: "Песня (Гёте; Иванов)".into(),
            identifier: 3,
            url: None,
            main_entity: None,
            categories: vec![
                NamedRef {
                    name: "Категория:Русская поэзия".into(),
                },
                NamedRef {
                    name: "Категория:Переводы с немецкого".into(),
                },
            ],
            templates: vec![],
            article_body: None,
        };
        assert_eq!(
            check_poem_candidate(&tr, &cfg),
            Err(RejectReason::Translation)
        );
    }

    #[test]
    fn rejects_pre_1918_orthography_in_body() {
        let body = "Въ лѣсу родилась ёлочка,\nОна въ лѣсу росла.";
        assert_eq!(check_body(body, 2), Err(RejectReason::Pre1918Orthography));

        let modern = "В лесу родилась ёлочка,\nОна в лесу росла.";
        assert_eq!(check_body(modern, 2), Ok(()));
    }

    fn base_poem(author: &str, year: Option<i32>) -> ParsedPoem {
        ParsedPoem {
            identifier: 10,
            page_name: "Test".into(),
            url: None,
            title: "Test".into(),
            author_name: author.into(),
            inline_born: None,
            inline_died: None,
            resolved_born: None,
            resolved_died: None,
            wikidata_id: None,
            year_created: year,
            pd_year: year,
            quality: 75,
            stanzas: vec![vec!["a".into(), "b".into()]],
            has_yo_tag: false,
            alt_titles: vec![],
            is_explicit_pd_old: false,
            has_us_only_pd: false,
            has_long_s: false,
            needs_parent_poetry_check: false,
        }
    }

    #[test]
    fn handles_pd_gate_for_known_and_unknown_death_years() {
        let cfg = FilterConfig::default();
        let mut authors = HashMap::new();
        authors.insert(
            filter::norm_author_key("Сергей Александрович Есенин"),
            AuthorInfo {
                born: Some(1895),
                died: Some(1925),
                wikidata_id: Some("Q31628".into()),
            },
        );
        authors.insert(
            filter::norm_author_key("Анна Андреевна Ахматова"),
            AuthorInfo {
                born: Some(1889),
                died: Some(1966),
                wikidata_id: Some("Q80440".into()),
            },
        );

        let mut p1 = base_poem("Сергей Александрович Есенин", Some(1924));
        assert_eq!(apply_pd_gate(&mut p1, &authors, &cfg), Ok(()));
        assert_eq!(p1.wikidata_id.as_deref(), Some("Q31628"));

        let mut p2 = base_poem("Анна Андреевна Ахматова", Some(1920));
        assert_eq!(
            apply_pd_gate(&mut p2, &authors, &cfg),
            Err(RejectReason::CopyrightedAuthor)
        );

        let mut p3 = base_poem("Неизвестный Поэт", Some(1920));
        assert_eq!(apply_pd_gate(&mut p3, &authors, &cfg), Ok(()));

        let mut p4 = base_poem("Неизвестный Поэт", Some(1930));
        assert_eq!(
            apply_pd_gate(&mut p4, &authors, &cfg),
            Err(RejectReason::UnknownDeathAfterCutoff)
        );

        let mut p5 = base_poem("Неизвестный Поэт", None);
        assert_eq!(
            apply_pd_gate(&mut p5, &authors, &cfg),
            Err(RejectReason::UnknownDeathNoYear)
        );
    }

    #[test]
    fn collapses_duplicate_editions_preferring_yo_and_merging_alt_titles() {
        let plain = ParsedPoem {
            identifier: 10,
            page_name: "Послание (Брюсов)".into(),
            url: None,
            title: "З. Н. Гиппиус (ранняя)".into(),
            author_name: "Валерий Яковлевич Брюсов".into(),
            inline_born: None,
            inline_died: Some(1924),
            resolved_born: None,
            resolved_died: Some(1924),
            wikidata_id: None,
            year_created: Some(1909),
            pd_year: Some(1909),
            quality: 50,
            stanzas: vec![vec![
                "Твои стихи поют как звучный ручей".into(),
                "И в нем косматый лесовик живет".into(),
            ]],
            has_yo_tag: false,
            alt_titles: vec![],
            is_explicit_pd_old: false,
            has_us_only_pd: false,
            has_long_s: false,
            needs_parent_poetry_check: false,
        };
        let yo = ParsedPoem {
            identifier: 20,
            page_name: "З. Н. Гиппиус (Брюсов)/Пути и Перепутья, 1909 (ВТ:Ё)".into(),
            url: None,
            title: "З. Н. Гиппиус".into(),
            author_name: "Валерий Яковлевич Брюсов".into(),
            inline_born: None,
            inline_died: Some(1924),
            resolved_born: None,
            resolved_died: Some(1924),
            wikidata_id: None,
            year_created: Some(1909),
            pd_year: Some(1909),
            quality: 75,
            stanzas: vec![
                vec!["Твои стихи поют как звучный ручей".into()],
                vec!["И в нём косматый лесовик живёт".into()],
            ],
            has_yo_tag: true,
            alt_titles: vec![],
            is_explicit_pd_old: false,
            has_us_only_pd: false,
            has_long_s: false,
            needs_parent_poetry_check: false,
        };

        let (winners, collapsed) = collapse_editions(vec![plain, yo]);
        assert_eq!(collapsed, 1);
        assert_eq!(winners.len(), 1);
        assert_eq!(winners[0].identifier, 20);
        assert_eq!(winners[0].title, "З. Н. Гиппиус");
        assert_eq!(winners[0].alt_titles, vec!["З. Н. Гиппиус (ранняя)"]);
    }

    #[test]
    fn deduplicates_against_poetree_zip() {
        let dir = std::env::temp_dir().join(format!("ws_pt_zip_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("ru.zip");

        let poetree_json = serde_json::json!({
            "id": "pu-1",
            "title": "Я помню чудное мгновенье",
            "body": [
                {"text": "Я помню чудное мгновенье:"},
                {"text": "Передо мной явилась ты,"},
                {"text": "Как мимолетное виденье,"},
                {"text": "Как гений чистой красоты."}
            ]
        })
        .to_string();

        {
            let file = File::create(&zip_path).unwrap();
            let mut zw = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            zw.start_file("ru/pu-1.json", opts).unwrap();
            zw.write_all(poetree_json.as_bytes()).unwrap();
            zw.finish().unwrap();
        }

        let idx = PoeTreeIndex::load(&zip_path).unwrap();
        assert_eq!(idx.poems_indexed, 1);
        assert!(idx.matches_text(
            "Эпиграф\nЯ помню чудное мгновенье,\nПередо мной явилась ты!\nКак мимолётное виденье"
        ));
        assert!(!idx.matches_text("Ты жива ещё, моя старушка?\nЖив и я. Привет тебе, привет!"));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn runs_streaming_tar_gz_pipeline_with_author_after_poem() {
        let dir = std::env::temp_dir().join(format!("ws_pipeline_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let tar_gz_path = dir.join("sample.tar.gz");
        let out_dir = dir.join("out");

        // Place poem BEFORE its author page to verify two-phase PD gating.
        let poem_html = r#"
            <span id="ws-author"><a href="./Есенин">Сергей Александрович Есенин</a></span>
            <span id="ws-title">Берёза</span>
            <div class="poem"><p>Белая берёза<br/>Под моим окном<br/>Принакрылась снегом,<br/>Точно серебром.</p></div>
        "#;
        let poem_line = make_article_json(
            101,
            "Берёза (Есенин)",
            &["Категория:Русская поэзия", "Категория:100%"],
            &["Шаблон:Отексте"],
            poem_html,
            None,
            None,
        );
        let author_line = make_article_json(
            1,
            "Сергей Александрович Есенин",
            &[
                "Категория:Все авторы",
                "Категория:Родившиеся в 1895 году",
                "Категория:Умершие в 1925 году",
            ],
            &["Шаблон:Обавторе"],
            "<html></html>",
            None,
            Some("Q31628"),
        );
        let ndjson = format!("{poem_line}\n{author_line}\n");

        {
            let file = File::create(&tar_gz_path).unwrap();
            let enc = GzEncoder::new(file, Compression::default());
            let mut tar_builder = tar::Builder::new(enc);
            let mut header = tar::Header::new_gnu();
            header.set_size(ndjson.len() as u64);
            header.set_mode(0o644);
            header.set_cksum();
            tar_builder
                .append_data(
                    &mut header,
                    "ruwikisource_namespace_0_0.ndjson",
                    ndjson.as_bytes(),
                )
                .unwrap();
            let enc = tar_builder.into_inner().unwrap();
            enc.finish().unwrap();
        }

        let report = run_extract(
            &tar_gz_path,
            &out_dir,
            None,
            None,
            None,
            &FilterConfig::default(),
        )
        .unwrap();
        assert_eq!(report.total_records, 2);
        assert_eq!(report.authors_indexed, 1);
        assert_eq!(report.pd_kept, 1);
        assert_eq!(report.written, 1);

        let out_file = out_dir.join("ws_101.json");
        assert!(out_file.exists());
        let saved: schema::PoeTreeOutput =
            serde_json::from_slice(&fs::read(&out_file).unwrap()).unwrap();
        assert_eq!(saved.id, "ws-101");
        assert_eq!(saved.source_corpus, "wikisource");
        assert_eq!(saved.title, "Берёза");
        assert_eq!(saved.author[0].name, "Сергей Александрович Есенин");
        assert_eq!(saved.author[0].died, Some(1925));
        assert_eq!(saved.author[0].wiki.as_deref(), Some("Q31628"));
        assert_eq!(saved.body.len(), 4);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn writes_compact_slice_and_reextracts_identically() {
        let dir = std::env::temp_dir().join(format!("ws_slice_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let input_path = dir.join("input.ndjson");
        let slice_path = dir.join("slice.ndjson.gz");
        let out_full = dir.join("out_full");
        let out_slice = dir.join("out_slice");

        let poem_html = r#"
            <span id="ws-author"><a href="./Есенин">Сергей Александрович Есенин</a></span>
            <span id="ws-title">Берёза</span>
            <div class="poem"><p>Белая берёза<br/>Под моим окном</p></div>
        "#;
        let poem_line = make_article_json(
            101,
            "Берёза (Есенин)",
            &["Категория:Русская поэзия"],
            &["Шаблон:Отексте"],
            poem_html,
            None,
            None,
        );
        let author_line = make_article_json(
            1,
            "Сергей Александрович Есенин",
            &["Категория:Все авторы", "Категория:Умершие в 1925 году"],
            &["Шаблон:Обавторе"],
            "<html></html>",
            None,
            Some("Q31628"),
        );
        let prose_line = make_article_json(
            202,
            "Какой-то указ",
            &["Категория:Законы Российской империи"],
            &[],
            "<p>Не стихи.</p>",
            None,
            None,
        );
        fs::write(
            &input_path,
            format!("{poem_line}\n{prose_line}\n{author_line}\n"),
        )
        .unwrap();

        let r1 = run_extract(
            &input_path,
            &out_full,
            None,
            None,
            Some(&slice_path),
            &FilterConfig::default(),
        )
        .unwrap();
        assert_eq!(r1.total_records, 3);
        assert_eq!(r1.slice_records, 2);
        assert_eq!(r1.written, 1);

        let r2 = run_extract(
            &slice_path,
            &out_slice,
            None,
            None,
            None,
            &FilterConfig::default(),
        )
        .unwrap();
        assert_eq!(r2.total_records, 2);
        assert_eq!(r2.authors_indexed, 1);
        assert_eq!(r2.written, 1);
        assert_eq!(
            fs::read(out_full.join("ws_101.json")).unwrap(),
            fs::read(out_slice.join("ws_101.json")).unwrap()
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn strips_parsoid_data_mw_and_uniq_markers() {
        let html = r#"
            <span id="ws-author"><a href="./Бальмонт">Константин Дмитриевич Бальмонт</a></span>
            <span id="ws-title">На пирамиде Уксмаль</span>
            <div class="poem" data-mw='{"name":"poem","body":{"extsrc":"<div class=\"epigraph2\">\nUNIQ--ref-00000001-QINU</div>"}}' id="mwCA">
              <p>Спроси безумного Ацтека, '"&#96;UNIQ--ref-00000001-QINU&#96;"'<br/>
              <span class="linenum">10&nbsp;</span>Спроси о цвете орхидей.</p>
            </div>
        "#;
        let parsed =
            html_parser::extract_from_article("На пирамиде Уксмаль (Бальмонт)", html, None, &[])
                .unwrap();
        let flat = parsed
            .stanzas
            .iter()
            .flatten()
            .cloned()
            .collect::<Vec<_>>()
            .join("\n");
        assert!(!flat.contains("epigraph2"), "leaked epigraph2: {flat}");
        assert!(!flat.contains("UNIQ--"), "leaked UNIQ marker: {flat}");
        assert!(!flat.contains("10"), "leaked linenum: {flat}");
        assert_eq!(
            parsed.stanzas[0],
            vec!["Спроси безумного Ацтека,", "Спроси о цвете орхидей."]
        );
    }

    #[test]
    fn keeps_ws_title_with_br_scoped_and_skips_hidden_staircase() {
        let html = r#"
            <table><tr><td>
              <span style="font-weight:bold"><span id="ws-title"><a href="./Эпиграммы">Эпиграммы</a><br/>IV. <a href="./Белый">А. Белый</a></span><span id="ws-subtitle"></span></span><br/>
              <span id="ws-author">автор <a href="./Черный">Саша Чёрный</a> (1880—1932)</span>
            </td></tr></table>
            <div class="poem"><p>Ты пёр<br/><span style="visibility: hidden">Ты пёр</span> на пядь земли</p></div>
        "#;
        let parsed =
            html_parser::extract_from_article("А. Белый (Саша Чёрный)", html, None, &[]).unwrap();
        assert_eq!(parsed.title, "Эпиграммы IV. А. Белый");
        assert_eq!(parsed.author_name, "Саша Чёрный");
        assert_eq!(parsed.inline_died, Some(1932));
        assert_eq!(parsed.stanzas[0], vec!["Ты пёр", "на пядь земли"]);
    }

    #[test]
    fn propagates_unambiguous_inline_death_years_only() {
        let dir = std::env::temp_dir().join(format!("ws_death_prop_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("input.ndjson");
        let out_dir = dir.join("out");

        let mk = |id: i64, name: &str, author_html: &str, line1: &str, line2: &str| {
            let html = format!(
                r#"{author_html}<span id="ws-title">Стих {id}</span><div class="poem"><p>{line1}<br/>{line2}</p></div>"#
            );
            make_article_json(
                id,
                name,
                &["Категория:Русская поэзия"],
                &["Шаблон:Отексте"],
                &html,
                None,
                None,
            )
        };

        // Consistent author (1887—1941): undated second poem should be kept.
        let l1 = mk(
            1,
            "Стих 1",
            r#"<span id="ws-author"><a href="./С">Игорь Северянин</a> (1887—1941)</span>"#,
            "Первая строка северянина раз",
            "Вторая строка северянина два",
        );
        let l2 = mk(
            2,
            "Стих 2",
            r#"<span id="ws-author"><a href="./С">Игорь Северянин</a></span>"#,
            "Третья строка северянина три",
            "Четвертая строка северянина четыре",
        );
        // Conflicting homonymous author (1910 vs 1980): undated third poem must NOT pass.
        let l3 = mk(
            3,
            "Стих 3",
            r#"<span id="ws-author"><a href="./Т">Иван Тёзка</a> (1850—1910)</span>"#,
            "Строка первого однофамильца",
            "Еще строка первого однофамильца",
        );
        let l4 = mk(
            4,
            "Стих 4",
            r#"<span id="ws-author"><a href="./Т">Иван Тёзка</a> (1910—1980)</span>"#,
            "Строка второго однофамильца",
            "Еще строка второго однофамильца",
        );
        let l5 = mk(
            5,
            "Стих 5",
            r#"<span id="ws-author"><a href="./Т">Иван Тёзка</a></span>"#,
            "Строка неясного однофамильца",
            "Еще строка неясного однофамильца",
        );

        fs::write(&input_path, format!("{l1}\n{l2}\n{l3}\n{l4}\n{l5}\n")).unwrap();
        let report = run_extract(
            &input_path,
            &out_dir,
            None,
            None,
            None,
            &FilterConfig::default(),
        )
        .unwrap();
        assert_eq!(report.written, 3);
        assert!(out_dir.join("ws_1.json").exists());
        assert!(out_dir.join("ws_2.json").exists());
        assert!(out_dir.join("ws_3.json").exists());
        assert!(!out_dir.join("ws_4.json").exists());
        assert!(!out_dir.join("ws_5.json").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn extracts_multiple_gzipped_files_from_directory_in_parallel() {
        let dir = std::env::temp_dir().join(format!("ws_par_dir_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let in_dir = dir.join("in");
        let out_dir = dir.join("out");
        fs::create_dir_all(&in_dir).unwrap();

        let write_gz = |path: PathBuf, content: &str| {
            let f = File::create(path).unwrap();
            let mut enc = GzEncoder::new(f, Compression::fast());
            enc.write_all(content.as_bytes()).unwrap();
            enc.finish().unwrap();
        };

        let poem1 = make_article_json(
            11,
            "Стих 11",
            &["Категория:Русская поэзия"],
            &["Шаблон:Отексте"],
            r#"<span id="ws-author"><a href="./А">Поэт Один</a> (1850—1910)</span><span id="ws-title">Первый</span><div class="poem"><p>Строка раз<br/>Строка два</p></div>"#,
            None,
            None,
        );
        let poem2 = make_article_json(
            22,
            "Стих 22",
            &["Категория:Русская поэзия"],
            &["Шаблон:Отексте"],
            r#"<span id="ws-author"><a href="./Б">Поэт Один</a></span><span id="ws-title">Второй</span><div class="poem"><p>Строка три<br/>Строка четыре</p></div>"#,
            None,
            None,
        );
        write_gz(in_dir.join("part000.ndjson.gz"), &format!("{poem1}\n"));
        write_gz(in_dir.join("part001.ndjson.gz"), &format!("{poem2}\n"));

        let report = run_extract(
            &in_dir,
            &out_dir,
            None,
            None,
            None,
            &FilterConfig::default(),
        )
        .unwrap();
        assert_eq!(report.total_records, 2);
        assert_eq!(report.written, 2);
        assert!(out_dir.join("ws_11.json").exists());
        assert!(out_dir.join("ws_22.json").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_snapshot_metadata_and_date() {
        let raw = r#"{
            "identifier": "ruwikisource_namespace_0",
            "date_modified": "2026-12-01T01:34:29.846846807Z",
            "chunks": [
                "ruwikisource_namespace_0_chunk_0",
                "ruwikisource_namespace_0_chunk_1"
            ]
        }"#;
        let meta: SnapshotMetadata = serde_json::from_str(raw).unwrap();
        assert_eq!(
            snapshot_date_from_modified(&meta.date_modified),
            "2026-12-01"
        );
        assert_eq!(meta.chunks.len(), 2);
        assert_eq!(meta.chunks[0], "ruwikisource_namespace_0_chunk_0");
        assert_eq!(snapshot_date_from_modified("2026-12"), "2026-12");
    }

    #[test]
    fn suppresses_unused_struct_warnings_in_tests() {
        let _ = (
            ArticleBody {
                html: None,
                wikitext: None,
            },
            EntityRef { identifier: None },
        );
    }

    fn make_en_article_json(
        id: i64,
        name: &str,
        cats: &[&str],
        templates: &[&str],
        html: &str,
        wikitext: Option<&str>,
    ) -> String {
        serde_json::json!({
            "name": name,
            "identifier": id,
            "url": format!("https://en.wikisource.org/wiki/{}", name.replace(' ', "_")),
            "categories": cats.iter().map(|c| serde_json::json!({"name": c})).collect::<Vec<_>>(),
            "templates": templates.iter().map(|t| serde_json::json!({"name": t})).collect::<Vec<_>>(),
            "article_body": {
                "html": html,
                "wikitext": wikitext,
            }
        })
        .to_string()
    }

    #[test]
    fn parses_en_standalone_poem_and_strict_pd_gate() {
        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            ..FilterConfig::default()
        };
        let html = r#"
            <span id="ws-title">Ozymandias</span>
            <span id="ws-author"><a href="./Author:Percy_Bysshe_Shelley">Percy Bysshe Shelley</a> (1792–1822)</span>
            <span id="ws-year">1818</span>
            <div class="poem"><p>I met a traveller from an antique land<br/>
            Who said: Two vast and trunkless legs of stone<br/>
            Stand in the desert. Near them, on the sand,<br/>
            Half sunk, a shattered visage lies, whose frown,</p></div>
        "#;
        let parsed = html_parser::extract_from_article_for_lang(
            "Ozymandias (Shelley)",
            html,
            None,
            &["Category:Poems".into(), "Category:PD-old".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(parsed.title, "Ozymandias");
        assert_eq!(parsed.author_name, "Percy Bysshe Shelley");
        assert_eq!(parsed.inline_died, Some(1822));
        assert_eq!(parsed.year_created, Some(1818));
        assert_eq!(parsed.stanzas[0].len(), 4);

        // Strict global life+70: author dying after 1955 MUST be rejected even with PD-old-60-US and year <= 1925.
        let mut frost = base_poem("Robert Frost", Some(1916));
        frost.is_explicit_pd_old = false;
        frost.has_us_only_pd = true;
        frost.inline_died = Some(1963);
        assert_eq!(
            apply_pd_gate(&mut frost, &HashMap::new(), &cfg),
            Err(RejectReason::CopyrightedAuthor)
        );

        // Unknown death year with explicit global PD-old passes.
        let mut pd_old = base_poem("Anonymous Victorian", None);
        pd_old.is_explicit_pd_old = true;
        assert_eq!(apply_pd_gate(&mut pd_old, &HashMap::new(), &cfg), Ok(()));
    }

    #[test]
    fn inherits_en_poetry_parent_and_extracts_section_title() {
        let dir = std::env::temp_dir().join(format!("ws_en_parent_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        // Subpage appears BEFORE parent page in the dump.
        let subpage_html = r#"
            <div class="wst-header">
              <span id="ws-title"><a href="../">The Raven and Other Poems</a></span>
              <span class="header-section-text">The Raven</span>
              <span id="ws-author"><a href="./Author:Edgar_Allan_Poe">Edgar Allan Poe</a></span>
            </div>
            <div class="poem"><p>Once upon a midnight dreary, while I pondered, weak and weary,<br/>
            Over many a quaint and curious volume of forgotten lore—</p></div>
        "#;
        let subpage = make_en_article_json(
            608877,
            "The Raven and Other Poems/The Raven",
            &["Category:Subpages"],
            &["Template:Header"],
            subpage_html,
            Some("{{header|title=[[../]]|author=Edgar Allan Poe|section=The Raven}}"),
        );
        let parent = make_en_article_json(
            608800,
            "The Raven and Other Poems",
            &[
                "Category:1845 works",
                "Category:PD-old",
                "Category:Collections of poetry",
            ],
            &["Template:Header"],
            r#"<span id="ws-author">Edgar Allan Poe</span><span id="ws-year">1845</span>"#,
            Some("{{header|title=The Raven and Other Poems|author=Edgar Allan Poe|year=1845}}"),
        );
        // Subpage of a non-poetry book must be dropped.
        let prose_sub = make_en_article_json(
            999,
            "Random Novel/Chapter 1",
            &["Category:Subpages"],
            &["Template:Header"],
            r#"<span id="ws-author">Some Author</span><div class="poem"><p>A short epigraph line<br/>Another epigraph line</p></div>"#,
            None,
        );
        // Parent that is a play must reject its subpages even if they contain <div class="poem">.
        let play_parent = make_en_article_json(
            500,
            "Hamlet",
            &["Category:Plays", "Category:PD-old"],
            &[],
            "",
            None,
        );
        let play_sub = make_en_article_json(
            501,
            "Hamlet/Act 1",
            &["Category:Poems"],
            &[],
            r#"<span id="ws-author">William Shakespeare</span><div class="poem"><p>Who's there?<br/>Nay, answer me.</p></div>"#,
            None,
        );

        fs::write(
            &input_path,
            format!("{subpage}\n{parent}\n{prose_sub}\n{play_parent}\n{play_sub}\n"),
        )
        .unwrap();

        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, None, None, &cfg).unwrap();
        assert_eq!(report.written, 1);
        let saved: schema::PoeTreeOutput =
            serde_json::from_slice(&fs::read(out_dir.join("ws_608877.json")).unwrap()).unwrap();
        assert_eq!(saved.title, "The Raven");
        assert_eq!(saved.author[0].name, "Edgar Allan Poe");
        assert_eq!(saved.year_created, Some(1845));
        assert!(!out_dir.join("ws_999.json").exists());
        assert!(!out_dir.join("ws_501.json").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn extracts_en_proofread_fallback_with_wst_gap_and_rejects_prose() {
        let verse_html = r#"
            <span id="ws-author">Rudyard Kipling</span>
            <span class="header-section-text">If—</span>
            <div class="prp-pages-output">
              <div class="wst-center tiInherit"><p><span>IF—</span></p></div>
              <div class="wst-block-center" style="width:fit-content;">
                <p><span class="smallcaps">If</span> you can keep your head when all about you<br/>
                <span class="wst-gap __gap" style="inline-size:2em"></span>Are losing theirs and blaming it on you;<br/>
                If you can trust yourself when all men doubt you,<br/>
                <span class="wst-gap __gap" style="inline-size:2em"></span>But make allowance for their doubting too:</p>
              </div>
            </div>
        "#;
        let parsed = html_parser::extract_from_article_for_lang(
            "Rewards and Fairies/If—",
            verse_html,
            None,
            &["Category:Poems".into(), "Category:Featured texts".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(parsed.title, "If—");
        assert_eq!(parsed.quality, 100);
        assert_eq!(parsed.stanzas.len(), 1);
        assert_eq!(parsed.stanzas[0].len(), 4);
        assert_eq!(
            parsed.stanzas[0][0],
            "If you can keep your head when all about you"
        );
        assert_eq!(
            parsed.stanzas[0][1],
            "  Are losing theirs and blaming it on you;"
        );

        let prose_html = r#"
            <span id="ws-author">John Doe</span>
            <span id="ws-title">An Essay</span>
            <div class="prp-pages-output">
              <p>This is a normal prose paragraph without line breaks explaining something at length.</p>
              <p>This is a second normal prose paragraph without line breaks continuing the discussion.</p>
            </div>
        "#;
        assert!(
            html_parser::extract_from_article_for_lang(
                "An Essay",
                prose_html,
                None,
                &["Category:Poems".into()],
                WikisourceLang::En,
            )
            .is_none()
        );
    }

    #[test]
    fn rejects_en_versions_disambig_translations_plays_and_old_english() {
        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            ..FilterConfig::default()
        };

        let make =
            |name: &str, cats: &[&str], tmpls: &[&str], wt: Option<&str>| EnterpriseArticle {
                name: name.into(),
                identifier: 1,
                url: None,
                main_entity: None,
                categories: cats
                    .iter()
                    .map(|c| NamedRef { name: (*c).into() })
                    .collect(),
                templates: tmpls
                    .iter()
                    .map(|t| NamedRef { name: (*t).into() })
                    .collect(),
                article_body: Some(ArticleBody {
                    html: None,
                    wikitext: wt.map(str::to_string),
                }),
            };

        assert_eq!(
            check_poem_candidate(
                &make(
                    "Sonnet 18 (Shakespeare)",
                    &["Category:Sonnets", "Category:Versions pages"],
                    &["Template:ShakespeareSonnetVersions"],
                    None
                ),
                &cfg
            ),
            Err(RejectReason::RevisionHub)
        );
        assert_eq!(
            check_poem_candidate(
                &make(
                    "The Raven",
                    &["Category:Mainspace disambiguation pages"],
                    &["Template:Disambiguation"],
                    None
                ),
                &cfg
            ),
            Err(RejectReason::Disambiguation)
        );
        assert_eq!(
            check_poem_candidate(
                &make(
                    "Faust",
                    &["Category:Poems"],
                    &["Template:Header"],
                    Some("{{header|translator = Bayard Taylor}}")
                ),
                &cfg
            ),
            Err(RejectReason::Translation)
        );
        assert_eq!(
            check_poem_candidate(&make("Macbeth", &["Category:Tragedies"], &[], None), &cfg),
            Err(RejectReason::DramaOrPlay)
        );
        assert_eq!(
            check_poem_candidate(
                &make("Beowulf", &["Category:Old English poetry"], &[], None),
                &cfg
            ),
            Err(RejectReason::OldOrMiddleEnglish)
        );
        assert_eq!(
            check_body_for_lang(
                "Hwæt! We Gardena in geardagum,\nþeodcyninga þrym gefrunon,",
                2,
                WikisourceLang::En
            ),
            Err(RejectReason::OldOrMiddleEnglish)
        );
        // Scots poetry (Burns) must NOT be rejected as Old/Middle English.
        assert_eq!(
            check_poem_candidate(
                &make(
                    "To a Mouse",
                    &["Category:Poems", "Category:Scottish poetry"],
                    &[],
                    None
                ),
                &cfg
            ),
            Ok(())
        );
    }

    #[test]
    fn collapses_long_s_editions_preferring_modern_and_drops_standalone_long_s() {
        let dir = std::env::temp_dir().join(format!("ws_en_longs_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        let archaic = make_en_article_json(
            1,
            "Elegy (1751)",
            &["Category:Poems", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">Thomas Gray</span><span id="ws-title">Elegy</span><div class="poem"><p>The curfew tolls the knell of parting day,<br/>The lowing herd wind ſlowly o'er the lea,</p></div>"#,
            None,
        );
        let modern = make_en_article_json(
            2,
            "Elegy (Modern)",
            &["Category:Poems", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">Thomas Gray</span><span id="ws-title">Elegy Written in a Country Churchyard</span><div class="poem"><p>The curfew tolls the knell of parting day,<br/>The lowing herd wind slowly o'er the lea,</p></div>"#,
            None,
        );
        let solo_long_s = make_en_article_json(
            3,
            "Obscure Scan",
            &["Category:Poems", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">Thomas Gray</span><span id="ws-title">Obscure Scan</span><div class="poem"><p>A ſolitary line with archaic spelling,<br/>Another ſolitary archaic verſe line.</p></div>"#,
            None,
        );

        fs::write(&input_path, format!("{archaic}\n{modern}\n{solo_long_s}\n")).unwrap();
        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, None, None, &cfg).unwrap();
        assert_eq!(report.collapsed_editions, 1);
        assert_eq!(report.dropped_long_s, 1);
        assert_eq!(report.written, 1);
        assert!(out_dir.join("ws_2.json").exists());
        assert!(!out_dir.join("ws_1.json").exists());
        assert!(!out_dir.join("ws_3.json").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn loads_poetree_author_death_years_with_last_first_flip() {
        let dir = std::env::temp_dir().join(format!("ws_en_pt_auth_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("en.zip");

        let poe_json = serde_json::json!({
            "id": "en-1",
            "title": "Annabel Lee",
            "author": [{"name": "Poe, Edgar Allan", "born": 1809, "died": "1849", "wiki": "Q16867"}],
            "body": [{"text": "It was many and many a year ago,"}]
        })
        .to_string();
        let frost_json = serde_json::json!({
            "id": "en-2",
            "title": "Mending Wall",
            "author": [{"name": "Frost, Robert", "born": 1874, "died": 1963, "wiki": "Q168728"}],
            "body": [{"text": "Something there is that doesn't love a wall,"}]
        })
        .to_string();
        {
            let f = File::create(&zip_path).unwrap();
            let mut zw = zip::ZipWriter::new(f);
            let opts = zip::write::SimpleFileOptions::default();
            zw.start_file("en/en-1.json", opts).unwrap();
            zw.write_all(poe_json.as_bytes()).unwrap();
            zw.start_file("en/en-2.json", opts).unwrap();
            zw.write_all(frost_json.as_bytes()).unwrap();
            zw.finish().unwrap();
        }

        let idx = PoeTreeIndex::load(&zip_path).unwrap();
        assert_eq!(idx.authors["edgar allan poe"].died, Some(1849));
        assert_eq!(
            idx.authors["edgar allan poe"].wikidata_id.as_deref(),
            Some("Q16867")
        );
        assert_eq!(idx.authors["robert frost"].died, Some(1963));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn strips_contributor_text_and_parent_prefix_and_rejects_translated_by() {
        let gosse_html = r#"
            <span class="header-section-text">Alere Flammam <span class="contributor-text">by Edmund Gosse</span></span>
            <span id="ws-author">Edmund Gosse</span>
            <div class="poem"><p>A flame burns bright<br/>Into the quiet night.</p></div>
        "#;
        let parsed = html_parser::extract_from_article_for_lang(
            "The Yellow Book/Volume 1/Alere Flammam",
            gosse_html,
            None,
            &["Category:Poems".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(parsed.title, "Alere Flammam");
        assert!(!parsed.is_translation);

        let trans_html = r#"
            <span class="header-section-text">The Pot of Flowers <span class="contributor-text">by Théophile Gautier, translated by Robert Louis Sanderson</span></span>
            <span id="ws-author">Pierre Jules Théophile Gautier</span>
            <div class="poem"><p>A flower in the garden<br/>Blooms under the sun.</p></div>
        "#;
        let trans = html_parser::extract_from_article_for_lang(
            "Library/The Pot of Flowers",
            trans_html,
            None,
            &["Category:Poems".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert!(trans.is_translation);

        let herrick_html = r#"
            <span class="header-section-text">Hesperides<br/>To His Muse</span>
            <span id="ws-author">Robert Herrick</span>
            <div class="poem"><p>Whither, mad maiden, wilt thou roam?<br/>Far safer 'twere to stay at home.</p></div>
        "#;
        let herrick = html_parser::extract_from_article_for_lang(
            "The Hesperides & Noble Numbers/Hesperides/To His Muse",
            herrick_html,
            None,
            &["Category:Poems".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(herrick.title, "To His Muse");

        let herrick_space_html = r#"
            <span class="header-section-text">Hesperides To the Most Illustrious</span>
            <span id="ws-author">Robert Herrick</span>
            <div class="poem"><p>Line one here<br/>Line two here.</p></div>
        "#;
        let herrick_space = html_parser::extract_from_article_for_lang(
            "The Hesperides & Noble Numbers/Hesperides/To the Most Illustrious",
            herrick_space_html,
            None,
            &["Category:Poems".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(herrick_space.title, "To the Most Illustrious");
    }

    #[test]
    fn rejects_publisher_imprint_pages() {
        let imprint_html = r#"
            <span id="ws-author">Edward Lear</span>
            <span id="ws-title">The Book of Nonsense</span>
            <div class="prp-pages-output">
              <div class="wst-block-center"><p>F. WARNE &amp; CO., LTD.<br/>—<br/>LONDON &amp; NEW YORK<br/>1887</p></div>
            </div>
        "#;
        assert!(
            html_parser::extract_from_article_for_lang(
                "The Book of Nonsense",
                imprint_html,
                None,
                &["Category:Poems".into()],
                WikisourceLang::En,
            )
            .is_none()
        );
        assert_eq!(
            check_body_for_lang(
                "F. WARNE & CO., LTD.\n—\nLONDON & NEW YORK\n1887",
                4,
                WikisourceLang::En
            ),
            Err(RejectReason::TooFewLines)
        );
    }

    #[test]
    fn author_dates_snapshot_blocks_post_1955_and_keeps_pre_1955() {
        let dir = std::env::temp_dir().join(format!("ws_en_ad_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let ad_path = dir.join("en_dates.json");
        let out_dir = dir.join("out");

        fs::write(
            &ad_path,
            serde_json::json!({
                "Carl Sandburg": {"born": 1878, "died": 1967, "wiki": "Q193608"},
                "Letitia Elizabeth Landon": {"born": 1802, "died": 1838, "wiki": "Q1760518"}
            })
            .to_string(),
        )
        .unwrap();

        let sandburg = make_en_article_json(
            1,
            "Fog",
            &["Category:Poems", "Category:1916 works"],
            &[],
            r#"<span id="ws-author">Carl Sandburg</span><span id="ws-title">Fog</span><span id="ws-year">1916</span><div class="poem"><p>The fog comes<br/>on little cat feet.</p></div>"#,
            None,
        );
        let landon = make_en_article_json(
            2,
            "Poetry",
            &["Category:Poems", "Category:1838 works"],
            &[],
            r#"<span id="ws-author">Letitia Elizabeth Landon</span><span id="ws-title">Poetry</span><span id="ws-year">1838</span><div class="poem"><p>It is a weary and a bitter hour<br/>When first the real disturbs the poet's world,</p></div>"#,
            None,
        );
        // Unknown author in 1918 MUST be rejected by En's stricter default 1895 undated cutoff.
        let unknown_1918 = make_en_article_json(
            3,
            "Modern Mystery",
            &["Category:Poems", "Category:1918 works"],
            &[],
            r#"<span id="ws-author">Mystery Poet 1918</span><span id="ws-title">Modern Mystery</span><span id="ws-year">1918</span><div class="poem"><p>Some modern verse line one<br/>Some modern verse line two</p></div>"#,
            None,
        );
        fs::write(
            &input_path,
            format!("{sandburg}\n{landon}\n{unknown_1918}\n"),
        )
        .unwrap();

        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, Some(&ad_path), None, &cfg).unwrap();
        assert_eq!(report.written, 1);
        assert!(!out_dir.join("ws_1.json").exists());
        assert!(out_dir.join("ws_2.json").exists());
        assert!(!out_dir.join("ws_3.json").exists());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn en_other_versions_template_kept_while_version_hubs_rejected() {
        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };
        let make = |name: &str, cats: &[&str], tmpls: &[&str]| EnterpriseArticle {
            name: name.into(),
            identifier: 1,
            url: None,
            main_entity: None,
            categories: cats
                .iter()
                .map(|c| NamedRef { name: (*c).into() })
                .collect(),
            templates: tmpls
                .iter()
                .map(|t| NamedRef { name: (*t).into() })
                .collect(),
            article_body: None,
        };

        assert_eq!(
            classify_poem_candidate(
                &make(
                    "Shakespeare's Sonnets (1883)/Sonnet 18",
                    &["Category:Renaissance poetry"],
                    &["Template:Other versions"],
                ),
                &cfg
            ),
            Ok(CandidateKind::Direct)
        );
        assert_eq!(
            classify_poem_candidate(
                &make(
                    "Shakespeare's Sonnets (1883)/Sonnet 18",
                    &["Category:Renaissance poetry"],
                    &["Template:Other_versions"],
                ),
                &cfg
            ),
            Ok(CandidateKind::Direct)
        );

        let parent_cats = vec!["Category:Sonnets".to_string()];
        let (_, parent_info) = build_parent_page_info_en(
            &make(
                "Shakespeare's Sonnets (1883)",
                &["Category:Sonnets"],
                &["Template:Other versions"],
            ),
            &parent_cats,
            false,
            Some("William Shakespeare".into()),
            Some(1564),
            Some(1616),
            Some(1883),
        )
        .expect("parent info should be indexed");
        assert!(parent_info.is_poetry_collection);
        assert!(!parent_info.is_rejected_parent);

        assert_eq!(
            check_poem_candidate(
                &make(
                    "Sonnet 18 (Shakespeare)",
                    &["Category:Sonnets"],
                    &["Template:Versions"],
                ),
                &cfg
            ),
            Err(RejectReason::RevisionHub)
        );
        assert_eq!(
            check_poem_candidate(
                &make(
                    "Sonnet 18 (Shakespeare)",
                    &["Category:Sonnets"],
                    &["Template:ShakespeareSonnetVersions"],
                ),
                &cfg
            ),
            Err(RejectReason::RevisionHub)
        );
    }

    #[test]
    fn en_author_extraction_skips_disambiguation_and_parses_title_dates() {
        let disambig = EnterpriseArticle {
            name: "Author:William Shakespeare".into(),
            identifier: 10,
            url: None,
            main_entity: Some(schema::EntityRef {
                identifier: Some("Q8018312".into()),
            }),
            categories: vec![NamedRef {
                name: "Category:Author disambiguation pages".into(),
            }],
            templates: Vec::new(),
            article_body: None,
        };
        assert!(extract_author_page_for_lang(&disambig, WikisourceLang::En).is_none());

        let shakespeare = EnterpriseArticle {
            name: "Author:William Shakespeare (1564-1616)".into(),
            identifier: 11,
            url: None,
            main_entity: Some(schema::EntityRef {
                identifier: Some("Q692".into()),
            }),
            categories: Vec::new(),
            templates: Vec::new(),
            article_body: None,
        };
        let (key, info) = extract_author_page_for_lang(&shakespeare, WikisourceLang::En)
            .expect("disambiguated author should be extracted");
        assert_eq!(key, "william shakespeare (1564-1616)");
        assert_eq!(info.born, Some(1564));
        assert_eq!(info.died, Some(1616));
        assert_eq!(info.wikidata_id.as_deref(), Some("Q692"));
    }

    #[test]
    fn en_extract_keeps_shakespeare_sonnets_and_isolates_homonymous_authors() {
        let dir = std::env::temp_dir().join(format!("ws_en_sonnets_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        let author_disambig = serde_json::json!({
            "name": "Author:William Shakespeare",
            "identifier": 100,
            "main_entity": {"identifier": "Q8018312"},
            "categories": [{"name": "Category:Author disambiguation pages"}],
            "templates": [{"name": "Template:Disambiguation"}],
        })
        .to_string();
        let author_shakespeare = serde_json::json!({
            "name": "Author:William Shakespeare (1564-1616)",
            "identifier": 101,
            "main_entity": {"identifier": "Q692"},
            "categories": [],
            "templates": [],
        })
        .to_string();
        let parent_1883 = make_en_article_json(
            102,
            "Shakespeare's Sonnets (1883)",
            &["Category:Sonnets"],
            &["Template:Other versions"],
            r#"<span id="ws-author">William Shakespeare</span><span id="ws-year">1883</span>"#,
            None,
        );
        let sonnet_html = r#"<span id="ws-author">William Shakespeare</span><span id="header_section_text">Sonnet 18</span><div class="poem"><p>Shall I compare thee to a summer's day?<br/>Thou art more lovely and more temperate:<br/>Rough winds do shake the darling buds of May,<br/>And summer's lease hath all too short a date;</p></div>"#;
        let sonnet_1883 = make_en_article_json(
            103,
            "Shakespeare's Sonnets (1883)/Sonnet 18",
            &["Category:Renaissance poetry", "Category:1883 works"],
            &["Template:Other versions"],
            sonnet_html,
            None,
        );
        let sonnet_1923 = make_en_article_json(
            104,
            "Shakespeare's Sonnets (1923) Yale/Text/Sonnet 18",
            &["Category:Renaissance poetry", "Category:1923 works"],
            &["Template:Other versions"],
            sonnet_html,
            None,
        );
        let sonnet_hub = make_en_article_json(
            105,
            "Sonnet 18 (Shakespeare)",
            &["Category:Sonnets", "Category:Versions pages"],
            &["Template:ShakespeareSonnetVersions"],
            "",
            None,
        );
        let john_smith_old = serde_json::json!({
            "name": "Author:John Smith (1600-1650)",
            "identifier": 106,
            "categories": [],
            "templates": [],
        })
        .to_string();
        let john_smith_new = serde_json::json!({
            "name": "Author:John Smith (1900-1980)",
            "identifier": 107,
            "categories": [],
            "templates": [],
        })
        .to_string();
        let john_smith_poem = make_en_article_json(
            108,
            "Ambiguous Poem",
            &["Category:Poems"],
            &[],
            r#"<span id="ws-author">John Smith</span><span id="ws-title">Ambiguous Poem</span><div class="poem"><p>Undated line one<br/>Undated line two</p></div>"#,
            None,
        );

        fs::write(
            &input_path,
            format!(
                "{author_disambig}\n{author_shakespeare}\n{parent_1883}\n{sonnet_1883}\n{sonnet_1923}\n{sonnet_hub}\n{john_smith_old}\n{john_smith_new}\n{john_smith_poem}\n"
            ),
        )
        .unwrap();

        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, None, None, &cfg).unwrap();
        assert_eq!(report.written, 1);
        assert_eq!(report.collapsed_editions, 1);
        assert_eq!(
            report.rejected_by_reason.get("revision_hub").copied(),
            Some(1)
        );
        assert!(!out_dir.join("ws_105.json").exists());
        assert!(!out_dir.join("ws_108.json").exists());

        let doc: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_103.json")).unwrap())
                .unwrap();
        assert_eq!(doc["author"][0]["name"], "William Shakespeare");
        assert_eq!(doc["author"][0]["born"], 1564);
        assert_eq!(doc["author"][0]["died"], 1616);
        assert!(doc.get("year_created").is_none());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn en_cleanup_strips_wst_pline_and_cleans_subpage_titles() {
        let sonnet_html = r#"
            <span class="header-section-text">The Text : Sonnet 18</span>
            <span id="ws-author">William Shakespeare</span>
            <div class="poem"><p>Shall I compare thee to a summer's day?<br/>
Thou art more lovely and more temperate:<br/>
Rough winds do shake the darling buds of May,<br/>
And summer's lease hath all too short a date: <span class="wst-pline wst-pline-r wst-pline-default3">4</span></p></div>
        "#;
        let parsed = html_parser::extract_from_article_for_lang(
            "Shakespeare's Sonnets (1923) Yale/Text/Sonnet 18",
            sonnet_html,
            None,
            &["Category:Subpages".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(parsed.title, "Sonnet 18");
        assert_eq!(
            parsed.stanzas[0][3],
            "And summer's lease hath all too short a date:"
        );

        let clarel_html = r#"
            <span class="header-section-text">Part 1, Canto 19: The Fulfillment</span>
            <span id="ws-author">Herman Melville</span>
            <div class="poem"><p>Such passion! But have hearts forgot<br/>That ties may hold their quiet lot <span class="wst-pline wst-pline-r">5</span></p></div>
        "#;
        let clarel = html_parser::extract_from_article_for_lang(
            "Clarel/Part 1/Canto 19",
            clarel_html,
            None,
            &["Category:Subpages".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(clarel.title, "Canto 19: The Fulfillment");
        assert_eq!(clarel.stanzas[0][1], "That ties may hold their quiet lot");

        // Do not chop a word that merely starts with the parent segment name.
        let parting_html = r#"
            <span class="header-section-text">Parting Words</span>
            <span id="ws-author">Anonymous</span>
            <div class="poem"><p>Farewell until we meet again<br/>Beyond the valley and the plain.</p></div>
        "#;
        let parting = html_parser::extract_from_article_for_lang(
            "Anthology/Part/Parting Words",
            parting_html,
            None,
            &["Category:Poems".into()],
            WikisourceLang::En,
        )
        .unwrap();
        assert_eq!(parting.title, "Parting Words");
    }

    #[test]
    fn en_cleanup_rejects_editorial_subpages_while_keeping_child_sonnets() {
        let dir = std::env::temp_dir().join(format!("ws_en_editorial_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        let cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };

        for bad in [
            "Shakespeare's Sonnets (1883)/Notes",
            "Shakespeare's Sonnets (1883)/Index",
            "Some Book/Glossary",
            "Some Book/Errata",
            "Shakespeare's Sonnets (1923) Yale/Text",
        ] {
            assert!(filter::is_en_editorial_subpage(bad), "expected {bad}");
            let art: schema::EnterpriseArticle = serde_json::from_str(&make_en_article_json(
                1,
                bad,
                &["Category:Poems"],
                &[],
                "",
                None,
            ))
            .unwrap();
            assert_eq!(
                classify_poem_candidate(&art, &cfg),
                Err(RejectReason::TableOfContents)
            );
        }

        // Full pipeline: `/Text` is rejected as a candidate itself, yet its children still inherit
        // from the root poetry parent `Shakespeare's Sonnets (1923) Yale`!
        let root_page = make_en_article_json(
            200,
            "Shakespeare's Sonnets (1923) Yale",
            &["Category:Sonnets", "Category:1923 works", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">William Shakespeare (1564-1616)</span><span id="ws-year">1923</span><div class="poem"><p>Root sample verse line one<br/>Root sample verse line two<br/>Root sample verse line three<br/>Root sample verse line four</p></div>"#,
            None,
        );
        let text_hub = make_en_article_json(
            201,
            "Shakespeare's Sonnets (1923) Yale/Text",
            &["Category:Subpages"],
            &[],
            r#"<span id="ws-author">William Shakespeare</span><div class="poem"><p>1 Onlie begetter: only inspirer<br/>3 Mr. W. H.; cf. n.</p></div>"#,
            None,
        );
        let child_1 = make_en_article_json(
            202,
            "Shakespeare's Sonnets (1923) Yale/Text/Sonnet 1",
            &["Category:Subpages"],
            &["Template:Other versions"],
            r#"<span class="header-section-text">The Text : Sonnet 1</span><span id="ws-author">William Shakespeare</span><div class="poem"><p>From fairest creatures we desire increase,<br/>That thereby beauty's rose might never die,<br/>But as the riper should by time decease,<br/>His tender heir might bear his memory.</p></div>"#,
            None,
        );
        let child_2 = make_en_article_json(
            203,
            "Shakespeare's Sonnets (1923) Yale/Text/Sonnet 2",
            &["Category:Subpages"],
            &["Template:Other versions"],
            r#"<span class="header-section-text">The Text : Sonnet 2</span><span id="ws-author">William Shakespeare</span><div class="poem"><p>When forty winters shall besiege thy brow,<br/>And dig deep trenches in thy beauty's field,<br/>Thy youth's proud livery, so gazed on now,<br/>Will be a tattered weed, of small worth held.</p></div>"#,
            None,
        );
        let notes = make_en_article_json(
            204,
            "Shakespeare's Sonnets (1923) Yale/Notes",
            &["Category:Subpages"],
            &[],
            r#"<span id="ws-author">William Shakespeare</span><div class="poem"><p>Quoted line one<br/>Quoted line two</p></div>"#,
            None,
        );
        let author = serde_json::json!({
            "name": "Author:William Shakespeare (1564-1616)",
            "identifier": 205,
            "main_entity": {"identifier": "Q692"},
            "categories": [],
            "templates": [],
        })
        .to_string();

        fs::write(
            &input_path,
            format!("{author}\n{root_page}\n{text_hub}\n{child_1}\n{child_2}\n{notes}\n"),
        )
        .unwrap();

        let report = run_extract(&input_path, &out_dir, None, None, None, &cfg).unwrap();
        assert_eq!(report.written, 2);
        assert!(!out_dir.join("ws_200.json").exists()); // container with 2 children dropped
        assert!(!out_dir.join("ws_201.json").exists()); // /Text editorial subpage dropped
        assert!(!out_dir.join("ws_204.json").exists()); // /Notes editorial subpage dropped
        let s1: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_202.json")).unwrap())
                .unwrap();
        assert_eq!(s1["title"], "Sonnet 1");
        assert!(s1.get("year_created").is_none());
        let s2: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_203.json")).unwrap())
                .unwrap();
        assert!(s2.get("year_created").is_none());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn en_cleanup_rejects_prose_dominated_pages_and_imprints() {
        let prose_para = "This is a lengthy critical introduction discussing the historical reception, editorial variants, typography, and bibliographical context of the nineteenth-century edition in exhaustive scholarly detail. ";
        let long_prose = prose_para.repeat(12);
        let prose_html = format!(
            r#"<span id="ws-title">Introduction</span><span id="ws-author">Edward Thomas</span><p>{long_prose}</p><div class="poem"><p>A short quoted verse line<br/>Another quoted verse line</p></div>"#
        );
        assert!(
            html_parser::extract_from_article_for_lang(
                "Edition/Introduction",
                &prose_html,
                None,
                &["Category:Poetry".into()],
                WikisourceLang::En,
            )
            .is_none()
        );

        let verse_intro_html = r#"
            <span id="ws-title">Introduction</span>
            <span id="ws-author">Letitia Elizabeth Landon</span>
            <p>A brief editorial note explaining the original publication year of this poem without overwhelming the verse.</p>
            <div class="poem"><p>Another year—again our page<br/>Goes wandering over sea and land,<br/>And gathers, in its pilgrimage,<br/>The shells on many a distant strand.</p></div>
        "#;
        assert!(
            html_parser::extract_from_article_for_lang(
                "Book/Introduction",
                verse_intro_html,
                None,
                &["Category:Poetry".into()],
                WikisourceLang::En,
            )
            .is_some()
        );

        assert_eq!(
            filter::check_body_for_lang(
                "Printed for Bernard Lintott, at the Cross-\nKeys between the Two Temple Gates in\nFleetstreet.\nPrice bound One Shilling Six-pence.",
                4,
                WikisourceLang::En
            ),
            Err(RejectReason::TooFewLines)
        );
    }

    #[test]
    fn collapse_editions_keeps_sonnets_sharing_a_closing_couplet() {
        let make_sonnet = |id: i64, title: &str, lines: &[&str]| ParsedPoem {
            identifier: id,
            page_name: format!("Sonnets/{title}"),
            url: None,
            title: title.to_string(),
            author_name: "William Shakespeare".to_string(),
            inline_born: Some(1564),
            inline_died: Some(1616),
            resolved_born: Some(1564),
            resolved_died: Some(1616),
            wikidata_id: Some("Q692".to_string()),
            year_created: Some(1609),
            pd_year: Some(1609),
            quality: 75,
            stanzas: vec![lines.iter().map(|s| (*s).to_string()).collect()],
            has_yo_tag: false,
            alt_titles: Vec::new(),
            is_explicit_pd_old: true,
            has_us_only_pd: false,
            has_long_s: false,
            needs_parent_poetry_check: false,
        };

        let s36 = make_sonnet(
            1,
            "Sonnet 36",
            &[
                "Let me confess that we two must be twain,",
                "Although our undivided loves are one:",
                "So shall those blots that do with me remain,",
                "Without thy help, by me be borne alone.",
                "In our two loves there is but one respect,",
                "Though in our lives a separable spite,",
                "Which though it alter not love's sole effect,",
                "Yet doth it steal sweet hours from love's delight.",
                "I may not evermore acknowledge thee,",
                "Lest my bewailed guilt should do thee shame,",
                "Nor thou with public kindness honour me,",
                "Unless thou take that honour from thy name:",
                "But do not so; I love thee in such sort,",
                "As thou being mine, mine is thy good report.",
            ],
        );
        let s96 = make_sonnet(
            2,
            "Sonnet 96",
            &[
                "Some say thy fault is youth, some wantonness;",
                "Some say thy grace is youth and gentle sport;",
                "Both grace and faults are loved of more and less;",
                "Thou makest faults graces that to thee resort.",
                "As on the finger of a throned queen",
                "The basest jewel will be well esteemed,",
                "So are those errors that in thee are seen",
                "To truths translated, and for true things deemed.",
                "How many lambs might the stern wolf betray,",
                "If like a lamb he could his looks translate!",
                "How many gazers mightst thou lead away,",
                "If thou wouldst use the strength of all thy state!",
                "But do not so; I love thee in such sort,",
                "As thou being mine, mine is thy good report.",
            ],
        );
        let s36_dup = make_sonnet(
            3,
            "Sonnet XXXVI",
            &[
                "Let me confess that we two must be twain,",
                "Although our undivided loves are one:",
                "So shall those blots that do with me remain,",
                "Without thy help, by me be borne alone.",
                "In our two loves there is but one respect,",
                "Though in our lives a separable spite,",
                "Which though it alter not love's sole effect,",
                "Yet doth it steal sweet hours from love's delight.",
                "I may not evermore acknowledge thee,",
                "Lest my bewailed guilt should do thee shame,",
                "Nor thou with public kindness honour me,",
                "Unless thou take that honour from thy name:",
                "But do not so, I love thee in such sort,",
                "As thou being mine, mine is thy good report.",
            ],
        );

        let (winners, collapsed) = collapse_editions(vec![s36, s96, s36_dup]);
        assert_eq!(collapsed, 1);
        assert_eq!(winners.len(), 2);
        let titles: Vec<&str> = winners.iter().map(|p| p.title.as_str()).collect();
        assert!(titles.contains(&"Sonnet 36"));
        assert!(titles.contains(&"Sonnet 96"));
    }

    #[test]
    fn poetree_index_does_not_drop_sonnet_for_short_quoted_overlap() {
        let mut idx = PoeTreeIndex::default();
        let unrelated_words = dedup::norm_words(
            "In ancient halls where shadows softly fell\n\
             The wandering bard recalled a passing tune\n\
             About the stars that shimmered in the well\n\
             Beneath the quietsilver harvest moon\n\
             And whispered to the evening air alone\n\
             Love is not love which alters when it alteration finds\n\
             Then turned away into the misty glen\n\
             Where silent pines kept watch beside the stream\n\
             No echo answered from the hills again\n\
             Save fading embers of a bygone dream",
        );
        idx.add_words(&unrelated_words);

        let sonnet_116 = "\
Let me not to the marriage of true minds
Admit impediments. Love is not love
Which alters when it alteration finds,
Or bends with the remover to remove:
O no! it is an ever-fixed mark
That looks on tempests and is never shaken;
It is the star to every wandering bark,
Whose worth's unknown, although his height be taken.
Love's not Time's fool, though rosy lips and cheeks
Within his bending sickle's compass come:
Love alters not with his brief hours and weeks,
But bears it out even to the edge of doom.
If this be error and upon me proved,
I never writ, nor no man ever loved.";
        assert!(!idx.matches_text(sonnet_116));

        let dup_sonnet = dedup::norm_words(sonnet_116);
        idx.add_words(&dup_sonnet);
        assert!(idx.matches_text(
            "Let me not to the marriage of true minds\n\
             Admit impediments. Love is not love\n\
             Which alters when it alteration finds,\n\
             Or bends with the remover to remove;\n\
             O, no, it is an ever-fixed mark\n\
             That looks on tempests and is never shaken;\n\
             It is the star to every wandering bark,\n\
             Whose worth's unknown, although his height be taken."
        ));
    }

    #[test]
    fn sanitizes_posthumous_and_pre_birth_years_while_preserving_pd_gate() {
        // Russian: ws-published after death is cleared from year_created.
        let sumarokov_html = r#"
            <span id="ws-title">Брат и сестра</span>
            <span id="ws-author">Александр Петрович Сумароков (1717–1777)</span>
            <span id="ws-published">1781</span>
            <div class="poem"><p>Строка первая стиха<br/>Строка вторая стиха</p></div>
        "#;
        let parsed_pub = html_parser::extract_from_article_for_lang(
            "Брат и сестра",
            sumarokov_html,
            None,
            &["Категория:Русская поэзия".into()],
            WikisourceLang::Ru,
        )
        .unwrap();
        assert_eq!(parsed_pub.year_created, Some(1781));
        assert_eq!(parsed_pub.pd_year, Some(1781));

        let mut p_pub = base_poem("Александр Петрович Сумароков", parsed_pub.year_created);
        p_pub.inline_born = Some(1717);
        p_pub.inline_died = Some(1777);
        p_pub.pd_year = parsed_pub.pd_year;
        assert_eq!(
            apply_pd_gate(&mut p_pub, &HashMap::new(), &FilterConfig::default()),
            Ok(())
        );
        assert_eq!(p_pub.year_created, None);

        // Russian: wikitext | ДАТАСОЗДАНИЯ = takes priority over HTML ws-published.
        let wt = "{{Отексте\n| НАЗВАНИЕ = Брат и сестра\n| ДАТАСОЗДАНИЯ = 1760\n}}";
        let parsed_wt = html_parser::extract_from_article_for_lang(
            "Брат и сестра",
            sumarokov_html,
            Some(wt),
            &["Категория:Русская поэзия".into()],
            WikisourceLang::Ru,
        )
        .unwrap();
        assert_eq!(parsed_wt.year_created, Some(1760));
        assert_eq!(parsed_wt.pd_year, Some(1760));

        // English: undated author inside an 1880 anthology parent (no parent author)
        // still passes apply_pd_gate via pd_year, yet does not inherit 1880 into year_created.
        let dir = std::env::temp_dir().join(format!("ws_en_anthology_pd_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        let anthology = make_en_article_json(
            300,
            "Victorian Verse Anthology",
            &["Category:Poetry collections", "Category:1880 works"],
            &[],
            r#"<span id="ws-year">1880</span>"#,
            None,
        );
        let child = make_en_article_json(
            301,
            "Victorian Verse Anthology/Forgotten Song",
            &["Category:Subpages"],
            &[],
            r#"<span id="ws-author">Obscure Poet</span><span class="header-section-text">Forgotten Song</span><div class="poem"><p>Soft falls the evening rain<br/>Across the silent lane.</p></div>"#,
            None,
        );
        fs::write(&input_path, format!("{anthology}\n{child}\n")).unwrap();

        let en_cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, None, None, &en_cfg).unwrap();
        assert_eq!(report.written, 1);
        let saved: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_301.json")).unwrap())
                .unwrap();
        assert!(saved.get("year_created").is_none());

        let _ = fs::remove_dir_all(&dir);

        // Corrupted lifespan (born > died) does not reject a valid year_created.
        let mut corrupted = base_poem("Shakhovskoy", Some(1832));
        corrupted.inline_born = Some(1877);
        corrupted.inline_died = Some(1846);
        assert_eq!(
            apply_pd_gate(&mut corrupted, &HashMap::new(), &FilterConfig::default()),
            Ok(())
        );
        assert_eq!(corrupted.year_created, Some(1832));
    }

    #[test]
    fn does_not_inherit_parent_year_or_dates_across_anthologies_or_anonymous() {
        let dir = std::env::temp_dir().join(format!("ws_en_no_poison_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join("en.ndjson");
        let out_dir = dir.join("out");

        // Periodical root Punch (1841, no author) -> subpage by C. L. Graves (1856-1944).
        let punch = make_en_article_json(
            400,
            "Punch",
            &["Category:Poetry", "Category:1841 works"],
            &[],
            r#"<span id="ws-year">1841</span>"#,
            None,
        );
        let graves_author = serde_json::json!({
            "name": "Author:C. L. Graves (1856-1944)",
            "identifier": 401,
            "categories": [],
            "templates": [],
        })
        .to_string();
        let graves_poem = make_en_article_json(
            402,
            "Punch/Burgomaster Max",
            &["Category:Poems"],
            &[],
            r#"<span id="ws-author">C. L. Graves</span><span class="header-section-text">Burgomaster Max</span><div class="poem"><p>Brave stood the burgomaster tall<br/>Against the tide beside the wall.</p></div>"#,
            None,
        );

        // Burns collection (1759-1796, year 1911) -> Anonymous subpage must not inherit
        // Burns's dates or year, nor poison another Anonymous poem.
        let burns_root = make_en_article_json(
            410,
            "The Merry Muses of Caledonia",
            &[
                "Category:Poetry collections",
                "Category:1911 works",
                "Category:PD-old",
            ],
            &[],
            r#"<span id="ws-author">Robert Burns (1759-1796)</span><span id="ws-year">1911</span>"#,
            None,
        );
        let anon_sub = make_en_article_json(
            411,
            "The Merry Muses of Caledonia/Old Ballad",
            &["Category:Poems", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">Anonymous</span><span class="header-section-text">Old Ballad</span><div class="poem"><p>Once long ago beneath the moon<br/>The piper played a merry tune.</p></div>"#,
            None,
        );
        let anon_other = make_en_article_json(
            412,
            "The Overflow of Clancy",
            &["Category:Poems", "Category:PD-old"],
            &[],
            r#"<span id="ws-author">Anonymous</span><span id="ws-title">The Overflow of Clancy</span><span id="ws-year">1892</span><div class="poem"><p>When Clancy struck the garden gate<br/>The neighbours came to watch his fate.</p></div>"#,
            None,
        );

        fs::write(
            &input_path,
            format!(
                "{punch}\n{graves_author}\n{graves_poem}\n{burns_root}\n{anon_sub}\n{anon_other}\n"
            ),
        )
        .unwrap();

        let en_cfg = FilterConfig {
            lang: WikisourceLang::En,
            max_undated_poem_year: WikisourceLang::En.default_max_undated_poem_year(),
            ..FilterConfig::default()
        };
        let report = run_extract(&input_path, &out_dir, None, None, None, &en_cfg).unwrap();
        assert_eq!(report.written, 3);

        let graves_doc: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_402.json")).unwrap())
                .unwrap();
        assert!(graves_doc.get("year_created").is_none());

        let anon_sub_doc: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_411.json")).unwrap())
                .unwrap();
        assert!(anon_sub_doc["author"][0].get("born").is_none());
        assert!(anon_sub_doc["author"][0].get("died").is_none());
        assert!(anon_sub_doc.get("year_created").is_none());

        let anon_other_doc: serde_json::Value =
            serde_json::from_str(&fs::read_to_string(out_dir.join("ws_412.json")).unwrap())
                .unwrap();
        assert!(anon_other_doc["author"][0].get("born").is_none());
        assert!(anon_other_doc["author"][0].get("died").is_none());
        assert_eq!(anon_other_doc["year_created"], 1892);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn collapse_editions_rescues_earliest_valid_year_from_collapsed_editions() {
        let lines_long_s = vec![vec![
            "Shall I compare thee to a ſummers day".into(),
            "Thou art more louely and more temperate".into(),
            "Rough windes do ſhake the darling buds of May".into(),
            "And ſummers leaſe hath all too ſhort a date".into(),
        ]];
        let lines_modern = vec![vec![
            "Shall I compare thee to a summers day".into(),
            "Thou art more lovely and more temperate".into(),
            "Rough winds do shake the darling buds of May".into(),
            "And summers lease hath all too short a date".into(),
        ]];

        let mut quarto = base_poem("William Shakespeare", Some(1609));
        quarto.identifier = 10;
        quarto.page_name = "Shake-speares Sonnets/Sonnet 18".into();
        quarto.title = "Sonnet 18".into();
        quarto.stanzas = lines_long_s;
        quarto.has_long_s = true;
        quarto.quality = 50;

        let mut yale = base_poem("William Shakespeare", None);
        yale.identifier = 20;
        yale.page_name = "Shakespeare's Sonnets (1923) Yale/Text/Sonnet 18".into();
        yale.title = "Sonnet 18".into();
        yale.stanzas = lines_modern;
        yale.has_long_s = false;
        yale.quality = 100;

        let (winners, collapsed) = collapse_editions(vec![quarto, yale]);
        assert_eq!(collapsed, 1);
        assert_eq!(winners.len(), 1);
        assert_eq!(winners[0].identifier, 20);
        assert_eq!(winners[0].year_created, Some(1609));

        // Two valid in-lifetime editions: higher quality wins and keeps the earlier year.
        let mut early = base_poem("John Keats", Some(1817));
        early.identifier = 30;
        early.page_name = "Poems (1817)/Sample".into();
        early.title = "Sample".into();
        early.quality = 50;
        early.stanzas = vec![vec![
            "A thing of beauty is a joy for ever".into(),
            "Its loveliness increases it will never".into(),
            "Pass into nothingness but still will keep".into(),
            "A bower quiet for us and a sleep".into(),
        ]];

        let mut later = base_poem("John Keats", Some(1821));
        later.identifier = 40;
        later.page_name = "Sample".into();
        later.title = "Sample".into();
        later.quality = 100;
        later.stanzas = early.stanzas.clone();

        let (winners2, collapsed2) = collapse_editions(vec![early, later]);
        assert_eq!(collapsed2, 1);
        assert_eq!(winners2.len(), 1);
        assert_eq!(winners2[0].identifier, 40);
        assert_eq!(winners2[0].year_created, Some(1817));
    }
}
