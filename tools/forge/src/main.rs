mod builder;
mod graph;
mod recipe;
mod source;

use std::path::PathBuf;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};

/// 2026-12-22 00:00 UTC, начало проекта.
const DEFAULT_EPOCH: u64 = 1_797_897_600;

/// Сборщик рецептов AMS.
#[derive(Parser)]
#[command(version)]
struct Cli {
    /// Корень репозитория AMS. По умолчанию ищется вверх от текущего каталога.
    #[arg(long, global = true)]
    root: Option<PathBuf>,
    /// Целевая архитектура.
    #[arg(long, global = true, default_value = std::env::consts::ARCH, value_parser = ["x86_64", "aarch64"])]
    arch: String,
    /// Число потоков сборки. GCC берёт до 1 ГБ памяти на поток, поэтому при ошибке
    /// «Killed» уменьши его. По умолчанию все ядра.
    #[arg(long, global = true, env = "FORGE_JOBS", value_parser = clap::value_parser!(u16).range(1..))]
    jobs: Option<u16>,
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Проверить все рецепты и зависимости.
    Check,
    /// Показать порядок сборки.
    Order { packages: Vec<String> },
    /// Собрать пакеты вместе с зависимостями, без имён собирается всё.
    Build {
        packages: Vec<String>,
        /// Пересобрать названные пакеты, даже если ничего не изменилось.
        #[arg(long, requires = "packages")]
        force: bool,
    },
    /// Показать, что соберёт build: имя и файл пакета. Ничего не собирает.
    Pending { packages: Vec<String> },
    /// Подписать пакеты и обновить базу репозитория pacman.
    Repo,
    /// Показать исходники названных пакетов или всех: пакет, лицензия, файл. Чего нет в кэше, скачивается.
    Sources { packages: Vec<String> },
}

fn find_root() -> Result<PathBuf> {
    let start = std::env::current_dir()?;
    for dir in start.ancestors() {
        if dir.join("recipes").is_dir() && dir.join("tools/forge").is_dir() {
            return Ok(dir.to_path_buf());
        }
    }
    bail!("корень AMS не найден, укажи --root")
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let root = match cli.root {
        Some(root) => root.canonicalize().context("неверный --root")?,
        None => find_root()?,
    };
    let recipes = recipe::load_all(&root.join("recipes"))?;
    let epoch = match std::env::var("SOURCE_DATE_EPOCH") {
        Ok(v) => v.parse().context("SOURCE_DATE_EPOCH должен быть числом")?,
        Err(_) => DEFAULT_EPOCH,
    };
    let keys = match std::env::var_os("AMS_KEYS") {
        Some(dir) => PathBuf::from(dir),
        None => PathBuf::from(std::env::var_os("HOME").context("не задан HOME")?)
            .join(".local/share/ams-keys"),
    };
    let env = builder::Env {
        root,
        keys,
        arch: cli.arch,
        jobs: cli.jobs.map_or_else(
            || std::thread::available_parallelism().map_or(1, |n| n.get()),
            usize::from,
        ),
        epoch,
    };

    match cli.command {
        Cmd::Check => {
            let plan = graph::plan(&recipes, &[])?;
            warn_missing(&plan);
            println!("рецептов: {}, ошибок нет", plan.order.len());
        }
        Cmd::Order { packages } => {
            for r in graph::plan(&recipes, &packages)?.order {
                println!("{} {}", r.package.name, r.full_version());
            }
        }
        Cmd::Build { packages, force } => {
            let plan = graph::plan(&recipes, &packages)?;
            warn_missing(&plan);
            for r in plan.order {
                let force = force && packages.contains(&r.package.name);
                builder::build(&env, &recipes, r, force)?;
            }
        }
        Cmd::Pending { packages } => {
            let plan = graph::plan(&recipes, &packages)?;
            for (r, path) in builder::pending(&env, &recipes, &plan.order)? {
                let file = path.strip_prefix(&env.root)?;
                println!("{}\t{}", r.package.name, file.display());
            }
        }
        Cmd::Repo => builder::update_repo(&env, &recipes)?,
        Cmd::Sources { packages } => {
            let wanted = |r: &&recipe::Recipe| {
                !r.package.bootstrap && (packages.is_empty() || packages.contains(&r.package.name))
            };
            for r in recipes.iter().filter(wanted) {
                for s in &r.sources {
                    let file = source::fetch(s, &env.root.join("out/cache"))?;
                    println!(
                        "{}-{}\t{}\t{}",
                        r.package.name,
                        r.full_version(),
                        r.package.license.join(", "),
                        file.display()
                    );
                }
            }
        }
    }
    Ok(())
}

fn warn_missing(plan: &graph::Plan) {
    for (package, dep) in &plan.missing {
        eprintln!("внимание: {package} требует {dep}, рецепта ещё нет");
    }
}
