//! Сборка рецепта в bubblewrap и упаковка в формат pacman.

use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Instant;

use anyhow::{Context, Result, bail, ensure};
use sha2::{Digest, Sha256};

use crate::recipe::{PackageArch, Recipe};
use crate::{graph, source};

pub struct Env {
    pub root: PathBuf,
    pub arch: String,
    pub jobs: usize,
    /// Время, которое получают все файлы пакета: без него сборка неповторяема.
    pub epoch: u64,
    /// Каталог GnuPG с ключом подписи, см. ci/key.sh.
    pub keys: PathBuf,
}

impl Env {
    pub fn repo_dir(&self) -> PathBuf {
        self.root.join("out/repo").join(&self.arch)
    }

    /// Инструменты сборки лежат отдельно, чтобы не попасть в репозиторий системы.
    fn package_path(&self, recipe: &Recipe) -> PathBuf {
        let dir = if recipe.package.bootstrap {
            self.root.join("out/bootstrap").join(&self.arch)
        } else {
            self.repo_dir()
        };
        dir.join(format!(
            "{}-{}-{}.pkg.tar.zst",
            recipe.package.name,
            recipe.full_version(),
            self.package_arch(recipe)
        ))
    }

    fn key_path(&self, recipe: &Recipe) -> PathBuf {
        self.root
            .join("out/keys")
            .join(&self.arch)
            .join(&recipe.package.name)
    }

    /// Отпечаток всего, что влияет на пакет. Совпал с прошлым: пересобирать незачем.
    fn key(&self, recipe: &Recipe, deps: &[&Recipe]) -> Result<String> {
        let mut hasher = Sha256::new();
        let mut add = |bytes: &[u8]| {
            hasher.update((bytes.len() as u64).to_le_bytes());
            hasher.update(bytes);
        };
        for part in [BUILD, PACK, &self.arch, &self.epoch.to_string()] {
            add(part.as_bytes());
        }
        if !recipe.package.bootstrap {
            add(SETUP.as_bytes());
        }
        add(&fs::read(recipe.dir.join("recipe.toml"))?);
        let mut files = Vec::new();
        list_files(&recipe.dir.join("files"), &mut files)?;
        files.sort();
        for file in files {
            // Путь внутри рецепта, а не полный: иначе перенос проекта пересоберёт всё.
            let inner = file.strip_prefix(&recipe.dir)?;
            add(inner.to_string_lossy().as_bytes());
            add(&fs::read(&file)?);
        }
        for dep in deps {
            add(dep.package.name.as_bytes());
            add(source::sha256_file(&self.package_path(dep))?.as_bytes());
        }
        Ok(source::hex(&hasher.finalize()))
    }

    fn package_arch<'a>(&'a self, recipe: &Recipe) -> &'a str {
        match recipe.package.arch {
            PackageArch::Any => "any",
            PackageArch::Native => &self.arch,
        }
    }
}

fn list_files(dir: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    if dir.is_dir() {
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            if entry.file_type()?.is_dir() {
                list_files(&entry.path(), out)?;
            } else {
                out.push(entry.path());
            }
        }
    }
    Ok(())
}

/// Окружение кросс-сборки: pkg-config и meson должны видеть только /sysroot.
const SETUP: &str = r#"
export PKG_CONFIG_LIBDIR=/sysroot/usr/lib/pkgconfig:/sysroot/usr/share/pkgconfig
export PKG_CONFIG_SYSROOT_DIR=/sysroot
cat > /build/cross.ini <<END
[binaries]
c = '$TARGET-gcc'
cpp = '$TARGET-g++'
ar = '$TARGET-ar'
strip = '$TARGET-strip'
objcopy = '$TARGET-objcopy'
ld = '$TARGET-ld'
pkg-config = '/usr/bin/pkg-config'

[properties]
sys_root = '/sysroot'
needs_exe_wrapper = true

[host_machine]
system = 'linux'
cpu_family = '${TARGET%%-*}'
cpu = '${TARGET%%-*}'
endian = 'little'
END
"#;

/// Распаковка источников и запуск `build.script`.
const BUILD: &str = r#"
set -euo pipefail
umask 022
cd "$srcdir"
for f in /build/sources/*; do
    [ -e "$f" ] || continue
    case "$f" in
        *.tar|*.tar.*|*.tgz) LC_ALL=C.UTF-8 bsdtar -xof "$f" ;;
        *) cp -- "$f" . ;;
    esac
done
( eval "$FORGE_SCRIPT" )

# Отладочные символы убираем своим strip: чужая архитектура хостовому не по зубам.
strip=/tools/bin/$TARGET-strip
if [ -z "$FORGE_BOOTSTRAP" ] && [ -x "$strip" ]; then
    find "$pkgdir" -type f -print0 | while IFS= read -r -d '' f; do
        [ "$(head -c4 "$f" | od -An -tx1 | tr -d ' \n')" = 7f454c46 ] || continue
        mode=$(stat -c %a "$f")
        chmod u+w "$f"
        case "$f" in
            *.o) "$strip" --strip-debug "$f" ;;
            *) "$strip" --strip-unneeded "$f" ;;
        esac
        chmod "$mode" "$f"
    done
fi
"#;

/// Тот же порядок действий, что у makepkg: .MTREE, затем сортированный архив.
/// Текст входит в отпечаток пакета, поэтому число потоков zstd подставляет `pack_script`.
const PACK: &str = r#"
set -euo pipefail
umask 022
cd "$pkgdir"
find . -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
size=$(find . -type f -printf '%s\n' | awk '{ s += $1 } END { print s + 0 }')
printf '%ssize = %s\n' "$FORGE_PKGINFO" "$size" > .PKGINFO
touch -d "@$SOURCE_DATE_EPOCH" .PKGINFO
list() { find . -mindepth 1 -printf '%P\0' | sort -z; }
list | LC_ALL=C.UTF-8 bsdtar -cnf - --format=mtree \
    --options='!all,use-set,type,uid,gid,mode,time,size,sha256,link' \
    --null --files-from - | gzip -n > /build/mtree
mv /build/mtree .MTREE
touch -d "@$SOURCE_DATE_EPOCH" .MTREE
list | LC_ALL=C.UTF-8 bsdtar --no-fflags -cnf - --null --files-from - | zstd -q "-$FORGE_LEVEL" -T1 -o "/build/out/$FORGE_FILE"
"#;

/// zstd делит данные на куски одинаково при любом `-T`, кроме `--single-thread`: архив от числа потоков не меняется.
fn pack_script(jobs: usize) -> String {
    PACK.replace(" -T1 ", &format!(" -T{jobs} "))
}

/// Пакеты из `order`, которые `build` стал бы собирать. Ничего не меняет.
pub fn pending<'a>(
    env: &Env,
    recipes: &[Recipe],
    order: &[&'a Recipe],
) -> Result<Vec<(&'a Recipe, PathBuf)>> {
    let mut found: Vec<(&Recipe, PathBuf)> = Vec::new();
    for recipe in order {
        let deps = graph::build_deps(recipes, recipe);
        let target = env.package_path(recipe);
        // Отпечаток зависит от готовых зависимостей. Пока их нет, его не посчитать.
        let waits = deps
            .iter()
            .any(|d| found.iter().any(|(r, _)| r.package.name == d.package.name));
        if waits || !is_fresh(env, recipe, &target, &env.key(recipe, &deps)?) {
            found.push((recipe, target));
        }
    }
    Ok(found)
}

fn is_fresh(env: &Env, recipe: &Recipe, target: &Path, key: &str) -> bool {
    target.is_file() && fs::read_to_string(env.key_path(recipe)).is_ok_and(|k| k == key)
}

pub fn build(env: &Env, recipes: &[Recipe], recipe: &Recipe, force: bool) -> Result<PathBuf> {
    let p = &recipe.package;
    let deps = graph::build_deps(recipes, recipe);
    let target = env.package_path(recipe);
    let key = env.key(recipe, &deps)?;
    let key_path = env.key_path(recipe);
    if !force && is_fresh(env, recipe, &target, &key) {
        println!("без изменений {} {}", p.name, recipe.full_version());
        return Ok(target);
    }
    if p.arch == PackageArch::Native && env.arch != std::env::consts::ARCH {
        bail!(
            "{}: кросс-сборка для {} ещё не реализована (этап 7)",
            p.name,
            env.arch
        );
    }

    let work = env.root.join("out/work").join(&p.name);
    if work.exists() {
        fs::remove_dir_all(&work)
            .with_context(|| format!("не удалось очистить {}", work.display()))?;
    }
    for sub in ["src", "pkg", "out", "sources", "files", "tools", "sysroot"] {
        fs::create_dir_all(work.join(sub))?;
    }

    let mut mounts = Vec::new();
    for s in &recipe.sources {
        let file = source::fetch(s, &env.root.join("out/cache"))?;
        mounts.push((file, format!("/build/sources/{}", s.file_name())));
    }
    let files = recipe.dir.join("files");
    if files.is_dir() {
        mounts.push((files, "/build/files".to_owned()));
    }

    let log = env.root.join("out/logs").join(format!("{}.log", p.name));
    fs::create_dir_all(env.root.join("out/logs"))?;
    fs::write(&log, "")?;

    for dep in &deps {
        unpack(&env.package_path(dep), &work, dep.package.bootstrap)?;
    }

    println!("сборка {} {}", p.name, recipe.full_version());
    let started = Instant::now();
    let mut cmd = sandbox(env, recipe, &work, &mounts)?;
    let setup = if p.bootstrap { "" } else { SETUP };
    cmd.env("FORGE_SCRIPT", format!("{setup}{}", recipe.build.script));
    run(
        cmd.args(["/usr/bin/bash", "-c", BUILD]),
        &log,
        &p.name,
        "сборка",
    )?;

    check_layout(&work.join("pkg"), recipe)?;

    let file = target
        .file_name()
        .context("нет имени пакета")?
        .to_string_lossy()
        .into_owned();
    let mut cmd = sandbox(env, recipe, &work, &[])?;
    cmd.env(
        "FORGE_PKGINFO",
        pkginfo(recipe, env.package_arch(recipe), env.epoch),
    )
    .env("FORGE_FILE", &file)
    .env("FORGE_LEVEL", if p.bootstrap { "3" } else { "19" });
    run(
        cmd.args(["/usr/bin/bash", "-c", &pack_script(env.jobs)]),
        &log,
        &p.name,
        "упаковка",
    )?;

    for path in [&target, &key_path] {
        fs::create_dir_all(path.parent().context("нет каталога")?)?;
    }
    fs::rename(work.join("out").join(&file), &target)?;
    fs::write(&key_path, key)?;
    // При ошибке каталог остаётся для разбора, после успеха он не нужен.
    fs::remove_dir_all(&work)?;
    println!(
        "готово {} за {} с",
        target.display(),
        started.elapsed().as_secs()
    );
    Ok(target)
}

/// Распаковывает зависимость: инструменты в /tools, пакеты системы в /sysroot.
fn unpack(package: &Path, work: &Path, bootstrap: bool) -> Result<()> {
    let mut cmd = Command::new("bsdtar");
    cmd.arg("-xf").arg(package);
    if bootstrap {
        cmd.arg("-C").arg(work.join("tools"));
        cmd.args(["--strip-components", "1"]);
    } else {
        cmd.arg("-C").arg(work.join("sysroot"));
    }
    cmd.args(["--exclude", ".PKGINFO", "--exclude", ".MTREE"]);
    let status = cmd.status().context("не найден bsdtar")?;
    ensure!(status.success(), "не распаковать {}", package.display());
    Ok(())
}

/// Вывод сборки идёт в журнал, на экран попадает только хвост при ошибке.
fn run(cmd: &mut Command, log: &Path, name: &str, stage: &str) -> Result<()> {
    let file = File::options().create(true).append(true).open(log)?;
    let status = cmd
        .stdout(file.try_clone()?)
        .stderr(file)
        .status()
        .context("не найден bwrap (bubblewrap)")?;
    if !status.success() {
        let text = String::from_utf8_lossy(&fs::read(log)?).into_owned();
        let lines: Vec<_> = text.lines().collect();
        eprintln!("{}", lines[lines.len().saturating_sub(30)..].join("\n"));
        bail!(
            "{name}: {stage} не удалась, {status}\nжурнал: {}",
            log.display()
        );
    }
    Ok(())
}

/// Песочница без сети. Из хоста видны только инструменты и только для чтения.
fn sandbox(
    env: &Env,
    recipe: &Recipe,
    work: &Path,
    mounts: &[(PathBuf, String)],
) -> Result<Command> {
    let mut cmd = Command::new("bwrap");
    cmd.env_clear()
        .env("PATH", "/tools/bin:/usr/bin:/usr/sbin")
        .env("HOME", "/build")
        .env("LC_ALL", "C")
        .env("TZ", "UTC")
        .env("SOURCE_DATE_EPOCH", env.epoch.to_string())
        .env("JOBS", env.jobs.to_string())
        .env("CFLAGS", "-O2 -pipe")
        .env("CXXFLAGS", "-O2 -pipe")
        .env("TARGET", format!("{}-ams-linux-gnu", env.arch))
        .env("HOST", format!("{}-pc-linux-gnu", std::env::consts::ARCH))
        .env(
            "FORGE_BOOTSTRAP",
            if recipe.package.bootstrap { "1" } else { "" },
        )
        .env("name", &recipe.package.name)
        .env("version", &recipe.package.version)
        .env("srcdir", "/build/src")
        .env("pkgdir", "/build/pkg")
        .env("filesdir", "/build/files");

    cmd.args(["--unshare-all", "--die-with-parent", "--new-session"])
        .args(["--uid", "0", "--gid", "0"])
        .args(["--ro-bind", "/usr", "/usr"]);
    for dir in ["bin", "sbin", "lib", "lib64"] {
        let host = Path::new("/").join(dir);
        if let Ok(link) = fs::read_link(&host) {
            cmd.arg("--symlink").arg(link).arg(&host);
        } else if host.is_dir() {
            cmd.arg("--ro-bind").arg(&host).arg(&host);
        }
    }
    for extra in ["/etc/alternatives", "/etc/ld.so.cache"] {
        cmd.args(["--ro-bind-try", extra, extra]);
    }
    cmd.args(["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"])
        .arg("--bind")
        .arg(work)
        .arg("/build");
    for dir in ["tools", "sysroot"] {
        cmd.arg("--ro-bind")
            .arg(work.join(dir))
            .arg(format!("/{dir}"));
    }
    for (from, to) in mounts {
        cmd.arg("--ro-bind").arg(from).arg(to);
    }
    cmd.args(["--chdir", "/build/src", "--"]);
    Ok(cmd)
}

fn pkginfo(recipe: &Recipe, arch: &str, epoch: u64) -> String {
    let p = &recipe.package;
    let mut out = format!(
        "pkgname = {0}\npkgbase = {0}\nxdata = pkgtype=pkg\npkgver = {1}\npkgdesc = {2}\n\
         url = {3}\nbuilddate = {epoch}\npackager = AMS forge\narch = {arch}\n",
        p.name,
        recipe.full_version(),
        p.description,
        p.url,
    );
    for (key, values) in [
        ("license", &p.license),
        ("replaces", &p.replaces),
        ("conflict", &p.conflicts),
        ("depend", &p.depends),
        ("backup", &p.backup),
    ] {
        for value in values {
            out += &format!("{key} = {value}\n");
        }
    }
    out
}

/// Пакет не должен быть пустым и не должен ломать объединённый /usr.
fn check_layout(pkg: &Path, recipe: &Recipe) -> Result<()> {
    let name = &recipe.package.name;
    let mut empty = true;
    for entry in fs::read_dir(pkg)? {
        let entry = entry?;
        empty = false;
        let file = entry.file_name();
        let file = file.to_string_lossy();
        let merged = ["bin", "sbin", "lib", "lib64"].contains(&file.as_ref());
        ensure!(
            !(merged && entry.file_type()?.is_dir()),
            "{name}: файлы в /{file}, а должны быть в /usr/{file}"
        );
        ensure!(
            file != "sysroot",
            "{name}: файлы в /sysroot, это путь времени сборки"
        );
        ensure!(
            (file == "tools") == recipe.package.bootstrap,
            "{name}: в /tools ставятся все инструменты сборки и только они, лишнее: /{file}"
        );
        ensure!(
            !file.starts_with('.'),
            "{name}: служебное имя в корне: {file}"
        );
    }
    ensure!(!empty, "{name}: пустой пакет, проверь установку в $pkgdir");
    for (dir, right) in [("usr/sbin", "usr/bin"), ("usr/lib64", "usr/lib")] {
        let real_dir = fs::symlink_metadata(pkg.join(dir)).is_ok_and(|m| m.is_dir());
        ensure!(
            !real_dir,
            "{name}: файлы в /{dir}, а должны быть в /{right}"
        );
    }
    ensure!(
        !pkg.join("usr/local").exists(),
        "{name}: файлы в /usr/local"
    );
    ensure!(
        !pkg.join("usr/share/info/dir").exists(),
        "{name}: /usr/share/info/dir общий для всех пакетов, удали его в рецепте"
    );
    Ok(())
}

/// Пересобирает базы репозитория из пакетов, у которых есть рецепт: ams для системы, apps для магазина.
pub fn update_repo(env: &Env, recipes: &[Recipe]) -> Result<()> {
    let ready = |wanted: fn(&Recipe) -> bool| -> Vec<PathBuf> {
        recipes
            .iter()
            .filter(|r| wanted(r))
            .map(|r| env.package_path(r))
            .filter(|path| path.is_file())
            .collect()
    };
    let system = ready(Recipe::in_system);
    ensure!(
        !system.is_empty(),
        "в {} нет собранных пакетов",
        env.repo_dir().display()
    );
    let key = signing_key(env)?;
    write_database(env, &key, "ams", &system)?;
    write_database(env, &key, "apps", &ready(Recipe::in_store))
}

fn write_database(env: &Env, key: &str, name: &str, packages: &[PathBuf]) -> Result<()> {
    let repo = env.repo_dir();
    for package in packages {
        sign(env, key, package)?;
    }
    for suffix in ["db", "files"] {
        for ext in ["", ".tar.gz", ".tar.gz.old"] {
            for sig in ["", ".sig"] {
                let old = repo.join(format!("{name}.{suffix}{ext}{sig}"));
                if old.symlink_metadata().is_ok() {
                    fs::remove_file(old)?;
                }
            }
        }
    }
    if packages.is_empty() {
        return Ok(());
    }
    let status = Command::new("repo-add")
        .args(["--quiet", "--sign", "--key", key])
        .arg(format!("{name}.db.tar.gz"))
        .args(packages)
        .env("GNUPGHOME", &env.keys)
        .current_dir(&repo)
        .status()
        .context("не найден repo-add (пакет pacman)")?;
    ensure!(status.success(), "repo-add завершился с ошибкой, {status}");
    println!("репозиторий {name}: пакетов {}, ключ {key}", packages.len());
    Ok(())
}

/// Отпечаток из рецепта ams-keyring: им же система проверяет пакеты.
fn signing_key(env: &Env) -> Result<String> {
    let path = env.root.join("recipes/base/ams-keyring/files/ams-trusted");
    let text = fs::read_to_string(&path)
        .context("нет ключа подписи пакетов, сначала запусти ci/key.sh")?;
    parse_trusted(&text).with_context(|| format!("неверный отпечаток в {}", path.display()))
}

/// Формат pacman-key: `ОТПЕЧАТОК:4:`. Подписывает первый ключ, остальным система тоже верит: так ключ меняют.
fn parse_trusted(text: &str) -> Result<String> {
    let first = text.lines().next().unwrap_or_default();
    let key = first.trim().trim_end_matches(":4:");
    ensure!(
        key.len() == 40 && key.bytes().all(|b| b.is_ascii_hexdigit()),
        "нужны 40 шестнадцатеричных цифр"
    );
    Ok(key.to_owned())
}

/// Подписывает пакет. Верную подпись не трогает: в ней записано время, новая была бы другой.
fn sign(env: &Env, key: &str, package: &Path) -> Result<()> {
    let mut sig = package.as_os_str().to_owned();
    sig.push(".sig");
    let sig = PathBuf::from(sig);
    let gpg = || {
        let mut cmd = Command::new("gpg");
        cmd.env("GNUPGHOME", &env.keys).arg("--quiet");
        cmd
    };
    if sig.is_file() {
        let out = gpg()
            .args(["--batch", "--status-fd", "1", "--verify"])
            .args([&sig, package])
            .output()
            .context("не найден gpg")?;
        let valid = format!("[GNUPG:] VALIDSIG {key} ");
        if out.status.success() && String::from_utf8_lossy(&out.stdout).contains(&valid) {
            return Ok(());
        }
        fs::remove_file(&sig)?;
    }
    let status = gpg()
        .args(["--local-user", key, "--detach-sign", "--output"])
        .args([&sig, package])
        .status()
        .context("не найден gpg")?;
    ensure!(
        status.success(),
        "не удалось подписать {}, ключ ищу в {}",
        package.display(),
        env.keys.display()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layout_rejects_files_outside_the_system() {
        let mut recipe = Recipe::parse(
            "[package]\nname = \"a\"\nversion = \"1\"\nrelease = 1\ndescription = \"\"\n\
             license = [\"MIT\"]\n[build]\nscript = \"true\"\n",
        )
        .unwrap();
        let root = std::env::temp_dir().join(format!("forge-layout-{}", std::process::id()));
        let mut check = |dir: &str, bootstrap: bool| {
            let pkg = root.join(dir.replace('/', "_"));
            fs::create_dir_all(pkg.join(dir)).unwrap();
            recipe.package.bootstrap = bootstrap;
            check_layout(&pkg, &recipe).is_ok()
        };
        assert!(check("usr/bin", false));
        for bad in [
            "bin",
            "sysroot/usr",
            "tools/bin",
            "usr/sbin",
            "usr/lib64",
            "usr/local",
            "usr/share/info/dir",
        ] {
            assert!(!check(bad, false), "должно быть отклонено: {bad}");
        }
        assert!(check("tools/lib", true));
        assert!(!check("usr/lib", true));
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn pack_threads_do_not_change_the_package() {
        // Другой текст PACK сменил бы отпечатки, и все пакеты собирались бы заново.
        assert_eq!(
            source::hex(&Sha256::digest(PACK)),
            "7d16950e96c7d82133d724648a0c5b0d8904cca505b2a2f1c2999199bd337285"
        );
        assert!(pack_script(12).contains(" -T12 -o "));

        // 40 МБ это несколько кусков: на уровне 3 в куске 8 МБ.
        let file = std::env::temp_dir().join(format!("forge-zstd-{}", std::process::id()));
        let mut state = 1u32;
        let data: Vec<u8> = std::iter::repeat_with(|| {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            b'a' + (state >> 28) as u8
        })
        .take(40 << 20)
        .collect();
        fs::write(&file, data).unwrap();
        // Из трубы, как в PACK: размера данных zstd заранее не знает.
        let pack = |threads: &str| {
            let out = Command::new("zstd")
                .args(["-q", "-3", threads, "-c"])
                .stdin(File::open(&file).unwrap())
                .output()
                .unwrap();
            assert!(out.status.success());
            out.stdout
        };
        let one = pack("-T1");
        for threads in ["-T2", "-T12"] {
            assert!(one == pack(threads), "другой архив с {threads}");
        }
        fs::remove_file(&file).unwrap();
    }

    #[test]
    fn trusted_key_must_be_a_full_fingerprint() {
        let key = "0123456789ABCDEF0123456789ABCDEF01234567";
        assert_eq!(parse_trusted(&format!("{key}:4:\n")).unwrap(), key);
        let two = format!("{key}:4:\n{}:4:\n", key.replace('0', "F"));
        assert_eq!(parse_trusted(&two).unwrap(), key);
        assert!(parse_trusted("").is_err());
        assert!(parse_trusted("89ABCDEF01234567:4:").is_err());
        assert!(parse_trusted(&format!("{key}:3:")).is_err());
    }

    #[test]
    fn pkginfo_has_the_fields_pacman_needs() {
        let r = Recipe::parse(
            "[package]\nname = \"a\"\nversion = \"1\"\nrelease = 2\ndescription = \"d\"\n\
             license = [\"MIT\", \"BSD\"]\ndepends = [\"b>=1\"]\nreplaces = [\"c\"]\nconflicts = [\"d\"]\n[build]\nscript = \"true\"\n",
        )
        .unwrap();
        let info = pkginfo(&r, "x86_64", 7);
        for line in [
            "pkgname = a",
            "pkgver = 1-2",
            "arch = x86_64",
            "builddate = 7",
            "license = BSD",
            "depend = b>=1",
            "replaces = c",
            "conflict = d",
        ] {
            assert!(info.lines().any(|l| l == line), "нет строки {line}");
        }
    }
}
