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
mod schema;

use crate::dedup::{PoeTreeIndex, collapse_editions};
use crate::filter::{
    FilterConfig, RejectReason, apply_pd_gate, check_body, check_poem_candidate,
    extract_author_page, is_poetry_slice_category,
};
use crate::schema::{AuthorInfo, EnterpriseArticle, ParsedPoem};

const ARCHIVE_URL: &str = "https://dumps.wikimedia.org/other/enterprise_html/runs/20250320/ruwikisource-NS0-20250320-ENTERPRISE-HTML.json.tar.gz";
const WME_LOGIN_URL: &str = "https://auth.enterprise.wikimedia.com/v1/login";
const WME_SNAPSHOT_BASE_URL: &str = "https://api.enterprise.wikimedia.com/v2/snapshots";
const BATCH_SIZE: usize = 1024;

#[derive(Parser)]
#[command(
    name = "wikisource_extractor",
    about = "Extract public-domain Russian poetry from Wikimedia Enterprise HTML snapshots into PoeTree-compatible JSON."
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Download a Wikimedia Enterprise HTML snapshot (monthly API or public 20250320 archive).
    Download {
        /// Output snapshot path (.tar.gz).
        #[arg(long, default_value = ".wikisource/ruwikisource_namespace_0.tar.gz")]
        output: PathBuf,

        /// Snapshot identifier for the Wikimedia Enterprise Snapshot API.
        #[arg(long, default_value = "ruwikisource_namespace_0")]
        snapshot: String,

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

    /// Extract public-domain Russian poems from a snapshot (.tar.gz, .ndjson.gz, or .ndjson).
    Extract {
        /// Input snapshot file (.tar.gz, .ndjson.gz, or .ndjson).
        #[arg(long)]
        input: PathBuf,

        /// Output directory for ws_<page_id>.json files.
        #[arg(long)]
        output_dir: PathBuf,

        /// Optional path to PoeTree ru.zip or extracted .poetree/ru/ directory for deduplication.
        #[arg(long)]
        poetree_ru: Option<PathBuf>,

        /// Public-domain cutoff for known author death year (inclusive).
        #[arg(long, default_value_t = 1955)]
        max_death_year: i32,

        /// Fallback PD cutoff for poem year when author death year is unknown (inclusive).
        #[arg(long, default_value_t = 1925)]
        max_undated_poem_year: i32,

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
        /// Snapshot identifier for the Wikimedia Enterprise Snapshot API.
        #[arg(long, default_value = "ruwikisource_namespace_0")]
        snapshot: String,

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

        /// Optional path to PoeTree ru.zip or extracted .poetree/ru/ directory for deduplication.
        #[arg(long)]
        poetree_ru: Option<PathBuf>,

        /// Public-domain cutoff for known author death year (inclusive).
        #[arg(long, default_value_t = 1955)]
        max_death_year: i32,

        /// Fallback PD cutoff for poem year when author death year is unknown (inclusive).
        #[arg(long, default_value_t = 1925)]
        max_undated_poem_year: i32,

        /// Include translated works (disabled by default due to separate translator copyrights).
        #[arg(long)]
        include_translations: bool,

        /// Optional path to write a compact gzipped NDJSON slice of authors and poetry records.
        #[arg(long)]
        slice_out: Option<PathBuf>,

        /// Optional path to write a JSON summary report.
        #[arg(long)]
        report: Option<PathBuf>,

        /// Optional path to write snapshot metadata JSON (snapshot_date, date_modified, written).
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
    total_records: usize,
    slice_records: usize,
    authors_indexed: usize,
    parsed_candidates: usize,
    rejected_by_reason: HashMap<String, usize>,
    pd_kept: usize,
    collapsed_editions: usize,
    poetree_poems_indexed: usize,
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
    poems: Vec<ParsedPoem>,
    rejects: HashMap<RejectReason, usize>,
    slice_indices: Vec<usize>,
    total: usize,
}

fn print_and_write_report(stats: &ExtractReport, report: Option<&Path>) -> Result<()> {
    println!(
        "Done: {} records scanned ({} saved to slice), {} authors indexed, {} PD poems kept, {} editions collapsed, {} matched PoeTree, {} written ({:.1}% with stanzas, {:.1}% with year).",
        stats.total_records,
        stats.slice_records,
        stats.authors_indexed,
        stats.pd_kept,
        stats.collapsed_editions,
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
            output,
            snapshot,
            username,
            password,
            access_token,
            archive,
        } => cmd_download(
            &output,
            &snapshot,
            username.as_deref(),
            password.as_deref(),
            access_token.as_deref(),
            archive,
        ),
        Commands::Extract {
            input,
            output_dir,
            poetree_ru,
            max_death_year,
            max_undated_poem_year,
            include_translations,
            slice_out,
            report,
        } => {
            let cfg = FilterConfig {
                max_death_year,
                max_undated_poem_year,
                include_translations,
            };
            let stats = run_extract(
                &input,
                &output_dir,
                poetree_ru.as_deref(),
                slice_out.as_deref(),
                &cfg,
            )?;
            print_and_write_report(&stats, report.as_deref())
        }
        Commands::ExtractEnterprise {
            snapshot,
            username,
            password,
            access_token,
            output_dir,
            poetree_ru,
            max_death_year,
            max_undated_poem_year,
            include_translations,
            slice_out,
            report,
            meta_out,
            temp_dir,
        } => {
            let cfg = FilterConfig {
                max_death_year,
                max_undated_poem_year,
                include_translations,
            };
            let token = resolve_enterprise_token(
                username.as_deref(),
                password.as_deref(),
                access_token.as_deref(),
            )?;
            let (stats, meta) = cmd_extract_enterprise(
                &snapshot,
                &token,
                &output_dir,
                poetree_ru.as_deref(),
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
                    "snapshot": snapshot,
                    "snapshot_date": snapshot_date_from_modified(&meta.date_modified),
                    "date_modified": meta.date_modified,
                    "written": stats.written,
                    "poetree_poems_indexed": stats.poetree_poems_indexed,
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

fn cmd_extract_enterprise(
    snapshot: &str,
    token: &str,
    output_dir: &Path,
    poetree_ru: Option<&Path>,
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

    let stats = finalize_extraction(state, slice_records, output_dir, poetree_ru, cfg)?;
    Ok((stats, meta))
}

fn cmd_download(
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
            "Downloading public 20250320 archive to {}...",
            output.display()
        );
        let status = Command::new("curl")
            .args(["-fL", "-C", "-", "--progress-bar", "-o"])
            .arg(&part_path)
            .arg(ARCHIVE_URL)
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
    candidates: Vec<ParsedPoem>,
    rejects: HashMap<RejectReason, usize>,
    total_records: usize,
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
    finalize_extraction(state, slice_records, output_dir, poetree_ru, cfg)
}

fn finalize_extraction(
    state: FileExtractState,
    slice_records: usize,
    output_dir: &Path,
    poetree_ru: Option<&Path>,
    cfg: &FilterConfig,
) -> Result<ExtractReport> {
    let FileExtractState {
        mut authors,
        candidates,
        mut rejects,
        total_records,
    } = state;

    let parsed_candidates = candidates.len();

    // Backfill unambiguous inline life dates per author (Russian Wikisource
    // author pages live in namespace 102, which is not in namespace 0 dumps).
    // Any conflicting death year across poems marks the author as ambiguous
    // (`None`) so homonymous authors are never cross-propagated.
    let mut inline_deaths: HashMap<String, Option<i32>> = HashMap::new();
    let mut inline_borns: HashMap<String, Option<i32>> = HashMap::new();
    for poem in &candidates {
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

    // Pass 2: Apply PD death-year gate after every author page has been indexed.
    let mut pd_poems: Vec<ParsedPoem> = Vec::with_capacity(candidates.len());
    let mut skipped_unknown_death: HashMap<String, usize> = HashMap::new();
    for mut poem in candidates {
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

    // Level 1: Internal Wikisource edition collapsing.
    let (winners, collapsed_editions) = collapse_editions(pd_poems);

    // Level 2: Cross-corpus deduplication against PoeTree RU.
    let mut poetree_poems_indexed = 0usize;
    let mut dropped_in_poetree = 0usize;
    let final_poems: Vec<ParsedPoem> = if let Some(pt_path) = poetree_ru {
        let pt_index = PoeTreeIndex::load(pt_path)?;
        poetree_poems_indexed = pt_index.poems_indexed;
        let mut kept = Vec::with_capacity(winners.len());
        for poem in winners {
            if pt_index.matches_text(&poem.body_text()) {
                dropped_in_poetree += 1;
            } else {
                kept.push(poem);
            }
        }
        kept
    } else {
        winners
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
        total_records,
        slice_records,
        authors_indexed: authors.len(),
        parsed_candidates,
        rejected_by_reason,
        pd_kept,
        collapsed_editions,
        poetree_poems_indexed,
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
    Result<ParsedPoem, RejectReason>,
    bool,
);

fn process_batch(lines: &[String], cfg: &FilterConfig) -> BatchResult {
    let items: Vec<LineResult> = lines.par_iter().map(|raw| process_line(raw, cfg)).collect();

    let mut result = BatchResult {
        authors: Vec::new(),
        poems: Vec::new(),
        rejects: HashMap::new(),
        slice_indices: Vec::new(),
        total: lines.len(),
    };

    for (idx, (author_opt, poem_res, keep_in_slice)) in items.into_iter().enumerate() {
        if keep_in_slice {
            result.slice_indices.push(idx);
        }
        if let Some(a) = author_opt {
            result.authors.push(a);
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
        return (None, Err(RejectReason::NoHtmlOrParseFailed), false);
    };

    let author_opt = extract_author_page(&article);
    let keep_in_slice = author_opt.is_some()
        || article
            .categories
            .iter()
            .any(|c| is_poetry_slice_category(&c.name));

    if let Err(reason) = check_poem_candidate(&article, cfg) {
        return (author_opt, Err(reason), keep_in_slice);
    }

    let Some(body) = article.article_body.as_ref() else {
        return (
            author_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };
    let Some(html) = body.html.as_deref() else {
        return (
            author_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };

    let cats: Vec<String> = article.categories.into_iter().map(|c| c.name).collect();
    let Some(extracted) =
        html_parser::extract_from_article(&article.name, html, body.wikitext.as_deref(), &cats)
    else {
        return (
            author_opt,
            Err(RejectReason::NoHtmlOrParseFailed),
            keep_in_slice,
        );
    };

    let line_count: usize = extracted.stanzas.iter().map(Vec::len).sum();
    let body_text = extracted
        .stanzas
        .iter()
        .map(|s| s.join("\n"))
        .collect::<Vec<_>>()
        .join("\n\n");

    if let Err(reason) = check_body(&body_text, line_count) {
        return (author_opt, Err(reason), keep_in_slice);
    }

    let has_yo_tag = article.name.contains("ВТ:Ё");

    (
        author_opt,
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
            quality: extracted.quality,
            stanzas: extracted.stanzas,
            has_yo_tag,
            alt_titles: Vec::new(),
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

        let base = |author: &str, year: Option<i32>| ParsedPoem {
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
            quality: 75,
            stanzas: vec![vec!["a".into(), "b".into()]],
            has_yo_tag: false,
            alt_titles: vec![],
        };

        let mut p1 = base("Сергей Александрович Есенин", Some(1924));
        assert_eq!(apply_pd_gate(&mut p1, &authors, &cfg), Ok(()));
        assert_eq!(p1.wikidata_id.as_deref(), Some("Q31628"));

        let mut p2 = base("Анна Андреевна Ахматова", Some(1920));
        assert_eq!(
            apply_pd_gate(&mut p2, &authors, &cfg),
            Err(RejectReason::CopyrightedAuthor)
        );

        let mut p3 = base("Неизвестный Поэт", Some(1920));
        assert_eq!(apply_pd_gate(&mut p3, &authors, &cfg), Ok(()));

        let mut p4 = base("Неизвестный Поэт", Some(1930));
        assert_eq!(
            apply_pd_gate(&mut p4, &authors, &cfg),
            Err(RejectReason::UnknownDeathAfterCutoff)
        );

        let mut p5 = base("Неизвестный Поэт", None);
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
            quality: 50,
            stanzas: vec![vec![
                "Твои стихи поют как звучный ручей".into(),
                "И в нем косматый лесовик живет".into(),
            ]],
            has_yo_tag: false,
            alt_titles: vec![],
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
            quality: 75,
            stanzas: vec![
                vec!["Твои стихи поют как звучный ручей".into()],
                vec!["И в нём косматый лесовик живёт".into()],
            ],
            has_yo_tag: true,
            alt_titles: vec![],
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

        let report =
            run_extract(&tar_gz_path, &out_dir, None, None, &FilterConfig::default()).unwrap();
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
        let report =
            run_extract(&input_path, &out_dir, None, None, &FilterConfig::default()).unwrap();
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

        let report = run_extract(&in_dir, &out_dir, None, None, &FilterConfig::default()).unwrap();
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
}
