//! Загрузка исходников с обязательной проверкой sha256.

use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

use anyhow::{Context, Result, bail, ensure};
use sha2::{Digest, Sha256};

use crate::recipe::{Archive, Git, Source};

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = File::open(path).with_context(|| format!("не открыть {}", path.display()))?;
    let mut hasher = Sha256::new();
    io::copy(&mut file, &mut hasher)?;
    Ok(hex(&hasher.finalize()))
}

/// Возвращает путь к проверенному файлу.
pub fn fetch(source: &Source, cache: &Path) -> Result<PathBuf> {
    match source {
        Source::Archive(a) => fetch_archive(a, &source.file_name(), cache),
        Source::Git(g) => fetch_git(g, &source.file_name(), cache),
    }
}

/// Хеш коммита охватывает всё содержимое, поэтому его сверяем при каждом обращении к кэшу.
fn fetch_git(source: &Git, file: &str, cache: &Path) -> Result<PathBuf> {
    let dir = cache.join(&source.commit);
    let repo = dir.join("repo.git");
    let git = |args: &[&str]| -> Result<String> {
        let out = Command::new("git")
            .arg("--git-dir")
            .arg(&repo)
            .args(["-c", "advice.detachedHead=false"])
            .args(args)
            .output()
            .context("не найден git")?;
        ensure!(
            out.status.success(),
            "git {}: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        );
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
    };

    let object = format!("{}^{{commit}}", source.commit);
    if !repo.is_dir() || git(&["cat-file", "-e", &object]).is_err() {
        eprintln!("загрузка {} {}", source.git, source.tag);
        fs::create_dir_all(&dir)?;
        git(&["init", "--quiet", "--bare"])?;
        let tag = format!("refs/tags/{}", source.tag);
        git(&["fetch", "--quiet", "--depth", "1", "--", &source.git, &tag])?;
        let actual = git(&["rev-parse", "FETCH_HEAD^{commit}"])?;
        ensure!(
            actual == source.commit,
            "тег {} указывает на другой коммит\n  ожидался {}\n  получен  {actual}",
            source.tag,
            source.commit
        );
    }
    let target = dir.join(file);
    let prefix = format!("--prefix={}/", file.trim_end_matches(".tar"));
    let output = format!("--output={}", target.display());
    git(&["archive", "--format=tar", &prefix, &output, &source.commit])?;
    Ok(target)
}

/// Хеш сверяется и для файла из кэша.
fn fetch_archive(source: &Archive, file: &str, cache: &Path) -> Result<PathBuf> {
    let dir = cache.join(&source.sha256);
    let target = dir.join(file);
    if target.is_file() {
        if sha256_file(&target)? == source.sha256 {
            return Ok(target);
        }
        eprintln!("кэш повреждён, качаю заново: {}", target.display());
    }

    fs::create_dir_all(&dir)?;
    let partial = dir.join("partial");
    eprintln!("загрузка {}", source.url);
    let status = Command::new("curl")
        .args(["--fail", "--location", "--silent", "--show-error"])
        .args([
            "--proto",
            "=https",
            "--retry",
            "5",
            "--retry-all-errors",
            "--output",
        ])
        .arg(&partial)
        .arg("--")
        .arg(&source.url)
        .status()
        .context("не найден curl")?;
    ensure!(status.success(), "не удалось скачать {}", source.url);

    let actual = sha256_file(&partial)?;
    if actual != source.sha256 {
        fs::remove_file(&partial)?;
        bail!(
            "sha256 не совпал: {}\n  ожидался {}\n  получен  {actual}",
            source.url,
            source.sha256
        );
    }
    fs::rename(&partial, &target)?;
    Ok(target)
}
