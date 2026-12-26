//! Формат рецепта `recipe.toml` и его проверка.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};
use serde::Deserialize;

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Recipe {
    pub package: Package,
    #[serde(default, rename = "source")]
    pub sources: Vec<Source>,
    pub build: Build,
    /// Каталог рецепта, заполняется при загрузке.
    #[serde(skip)]
    pub dir: PathBuf,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Package {
    pub name: String,
    pub version: String,
    pub release: u32,
    pub description: String,
    #[serde(default)]
    pub url: String,
    pub license: Vec<String>,
    #[serde(default)]
    pub arch: PackageArch,
    /// Инструмент сборки: работает на хосте, лежит в /tools, в систему не попадает.
    #[serde(default)]
    pub bootstrap: bool,
    #[serde(default)]
    pub depends: Vec<String>,
    #[serde(default)]
    pub makedepends: Vec<String>,
    /// Настройки, которые обновление не должно затирать: пути без ведущего `/`.
    #[serde(default)]
    pub backup: Vec<String>,
    /// Прежние пакеты, вместо которых обновление ставит этот.
    #[serde(default)]
    pub replaces: Vec<String>,
    #[serde(default)]
    pub conflicts: Vec<String>,
    /// Программа магазина, которая входит и в саму AMS.
    #[serde(default)]
    pub preinstalled: bool,
}

/// `native`: пакет зависит от процессора, `any`: одинаков для всех.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PackageArch {
    #[default]
    Native,
    Any,
}

/// Архив по `url` с `sha256` или тег git с точным `commit`.
#[derive(Debug, Clone, Deserialize)]
#[serde(untagged)]
pub enum Source {
    Archive(Archive),
    Git(Git),
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Archive {
    pub url: String,
    pub sha256: String,
}

/// Тег можно передвинуть, поэтому верим только хешу коммита.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Git {
    pub git: String,
    pub tag: String,
    pub commit: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Build {
    pub script: String,
}

impl Source {
    fn url(&self) -> &str {
        match self {
            Self::Archive(a) => &a.url,
            Self::Git(g) => &g.git,
        }
    }

    /// Имя файла в `/build/sources`. Из git получается `<репозиторий>-<тег>.tar`.
    /// Если у разных источников имя одно, своё пишется в адресе после `#`: на сервер эта часть не уходит.
    pub fn file_name(&self) -> String {
        let last = self.url().rsplit('/').next().unwrap_or_default();
        match self {
            Self::Archive(_) => last.rsplit('#').next().unwrap_or_default().to_owned(),
            Self::Git(g) => format!("{last}-{}.tar", g.tag),
        }
    }

    fn validate(&self) -> Result<()> {
        let url = self.url();
        ensure!(
            url.starts_with("https://"),
            "источник должен быть по https: {url}"
        );
        let file = self.file_name();
        ensure!(
            !file.starts_with(['.', '-', '~'])
                && file.len() > 1
                && file
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || "._+-~".contains(c)),
            "из адреса не получается имя файла: {url}"
        );
        let (field, value, length) = match self {
            Self::Archive(a) => ("sha256", &a.sha256, 64),
            Self::Git(g) => ("commit", &g.commit, 40),
        };
        ensure!(
            value.len() == length
                && value
                    .chars()
                    .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c)),
            "{field} должен состоять из {length} символов 0-9a-f: {url}"
        );
        Ok(())
    }
}

impl Recipe {
    pub fn parse(text: &str) -> Result<Self> {
        let recipe: Self = toml::from_str(text)?;
        recipe.validate()?;
        Ok(recipe)
    }

    pub fn load(path: &Path) -> Result<Self> {
        let text = std::fs::read_to_string(path)
            .with_context(|| format!("не удалось прочитать {}", path.display()))?;
        let mut recipe =
            Self::parse(&text).with_context(|| format!("ошибка в {}", path.display()))?;
        recipe.dir = path.parent().unwrap_or(Path::new(".")).to_path_buf();
        Ok(recipe)
    }

    /// Программа магазина: рецепты из каталога apps.
    pub fn in_store(&self) -> bool {
        self.dir
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|group| group == "apps")
    }

    /// Программы магазина попадают в базу системы, только если стоят в ней с самого начала.
    pub fn in_system(&self) -> bool {
        !self.package.bootstrap && (!self.in_store() || self.package.preinstalled)
    }

    pub fn full_version(&self) -> String {
        format!("{}-{}", self.package.version, self.package.release)
    }

    fn validate(&self) -> Result<()> {
        let p = &self.package;
        ensure!(
            is_valid_name(&p.name),
            "недопустимое имя пакета: {:?}",
            p.name
        );
        ensure!(
            !p.version.is_empty()
                && p.version
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || "._+".contains(c)),
            "недопустимая версия: {:?}",
            p.version
        );
        ensure!(p.release >= 1, "release начинается с 1");
        ensure!(!p.license.is_empty(), "не указана лицензия");

        // Перевод строки в поле позволил бы дописать в .PKGINFO чужие ключи.
        let fields = [&p.description, &p.url];
        for value in fields.into_iter().chain(&p.license) {
            ensure!(
                !value.chars().any(char::is_control),
                "управляющий символ в поле: {value:?}"
            );
        }
        for dep in [&p.depends, &p.makedepends, &p.replaces, &p.conflicts]
            .into_iter()
            .flatten()
        {
            ensure!(
                is_valid_name(dep_name(dep)) && !dep.chars().any(|c| c.is_control() || c == ' '),
                "недопустимая зависимость: {dep:?}"
            );
        }
        for path in &p.backup {
            ensure!(
                path.starts_with("etc/") && !path.chars().any(char::is_control),
                "backup принимает только пути вида etc/...: {path:?}"
            );
        }
        for source in &self.sources {
            source.validate()?;
        }
        ensure!(!self.build.script.trim().is_empty(), "пустой build.script");
        Ok(())
    }
}

/// Имя зависимости без условия на версию: `glibc>=2.44` -> `glibc`.
pub fn dep_name(dep: &str) -> &str {
    dep.split(['<', '>', '=']).next().unwrap_or(dep)
}

fn is_valid_name(name: &str) -> bool {
    let ok = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c);
    !name.is_empty() && !name.starts_with(['-', '.']) && name.chars().all(ok)
}

/// Находит все `recipe.toml` внутри каталога, порядок стабильный.
pub fn load_all(root: &Path) -> Result<Vec<Recipe>> {
    let mut found = Vec::new();
    let mut queue = vec![root.to_path_buf()];
    while let Some(dir) = queue.pop() {
        let entries = std::fs::read_dir(&dir)
            .with_context(|| format!("не удалось открыть {}", dir.display()))?;
        for entry in entries {
            let entry = entry?;
            if entry.file_type()?.is_dir() {
                queue.push(entry.path());
            } else if entry.file_name() == "recipe.toml" {
                found.push(entry.path());
            }
        }
    }
    found.sort();
    found.iter().map(|p| Recipe::load(p)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = r#"
[package]
name = "zlib"
version = "1.3.2"
release = 1
description = "Библиотека сжатия"
license = ["Zlib"]
depends = ["glibc>=2.44"]

[[source]]
url = "https://example.org/zlib-1.3.2.tar.gz"
sha256 = "bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16"

[build]
script = "make"
"#;

    #[test]
    fn accepts_a_correct_recipe() {
        let r = Recipe::parse(GOOD).unwrap();
        assert_eq!(r.full_version(), "1.3.2-1");
        assert_eq!(r.package.arch, PackageArch::Native);
        assert_eq!(r.sources[0].file_name(), "zlib-1.3.2.tar.gz");
        assert_eq!(dep_name(&r.package.depends[0]), "glibc");
        let named = GOOD.replace("zlib-1.3.2.tar.gz", "v1.3.2.zip#zlib-v1.3.2.zip");
        let named = Recipe::parse(&named).unwrap();
        assert_eq!(named.sources[0].file_name(), "zlib-v1.3.2.zip");
    }

    #[test]
    fn rejects_unsafe_recipes() {
        let cases = [
            ("https://", "http://"),
            ("bb329a", "XX329a"),
            ("name = \"zlib\"", "name = \"../zlib\""),
            ("version = \"1.3.2\"", "version = \"1.3-2\""),
            ("zlib-1.3.2.tar.gz\"", "..\""),
            ("Библиотека сжатия", "a\\npkgname = evil"),
            ("release = 1", "release = 1\nunknown = 2"),
        ];
        for (from, to) in cases {
            let text = GOOD.replacen(from, to, 1);
            assert_ne!(text, GOOD, "замена {from} не сработала");
            assert!(Recipe::parse(&text).is_err(), "должно быть отклонено: {to}");
        }
    }

    #[test]
    fn a_git_source_needs_an_exact_commit() {
        let commit = "ecf7f5702bb2052b7a69cab3fe7d37bc3b9ad77b";
        let with = |commit: &str| {
            let head = GOOD.split("[[source]]").next().unwrap();
            Recipe::parse(&format!(
                "{head}[[source]]\ngit = \"https://example.org/a/systemd\"\ntag = \"v1.2\"\n\
                 commit = {commit:?}\n[build]\nscript = \"true\"\n"
            ))
        };
        assert_eq!(
            with(commit).unwrap().sources[0].file_name(),
            "systemd-v1.2.tar"
        );
        assert!(with("v1.2").is_err());
        assert!(with(&commit[..39]).is_err());
    }

    #[test]
    fn a_source_without_a_checksum_is_an_error() {
        let text: String = GOOD
            .lines()
            .filter(|l| !l.starts_with("sha256"))
            .map(|l| format!("{l}\n"))
            .collect();
        assert!(Recipe::parse(&text).is_err());
    }
}
