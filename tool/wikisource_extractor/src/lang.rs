use clap::ValueEnum;

/// Supported Wikisource language editions for extraction.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, ValueEnum)]
pub enum WikisourceLang {
    /// Russian Wikisource (`ru.wikisource.org`).
    #[default]
    Ru,
    /// English Wikisource (`en.wikisource.org`).
    En,
}

impl WikisourceLang {
    /// ISO 639-1 language code (`"ru"` or `"en"`).
    pub fn code(self) -> &'static str {
        match self {
            Self::Ru => "ru",
            Self::En => "en",
        }
    }

    /// Default Wikimedia Enterprise namespace-0 snapshot identifier.
    pub fn default_snapshot(self) -> &'static str {
        match self {
            Self::Ru => "ruwikisource_namespace_0",
            Self::En => "enwikisource_namespace_0",
        }
    }

    /// Safe default cutoff year for works without a known author death year.
    ///
    /// Russian has author pages in dump/inline dates (1925); English uses a
    /// stricter 1895 fallback so modern authors missing from the offline
    /// author-dates snapshot cannot leak post-1955 copyrighted works.
    pub fn default_max_undated_poem_year(self) -> i32 {
        match self {
            Self::Ru => 1925,
            Self::En => 1895,
        }
    }

    /// Zero-auth public 20250320 Enterprise HTML archive URL for local testing.
    pub fn archive_url(self) -> &'static str {
        match self {
            Self::Ru => {
                "https://dumps.wikimedia.org/other/enterprise_html/runs/20250320/ruwikisource-NS0-20250320-ENTERPRISE-HTML.json.tar.gz"
            }
            Self::En => {
                "https://dumps.wikimedia.org/other/enterprise_html/runs/20250320/enwikisource-NS0-20250320-ENTERPRISE-HTML.json.tar.gz"
            }
        }
    }
}
