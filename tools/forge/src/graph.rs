//! Порядок сборки по зависимостям.

use std::collections::{BTreeMap, BTreeSet};

use anyhow::{Result, bail, ensure};

use crate::recipe::{Recipe, dep_name};

#[derive(Debug)]
pub struct Plan<'a> {
    pub order: Vec<&'a Recipe>,
    /// Зависимости, для которых рецепта пока нет: (пакет, зависимость).
    pub missing: Vec<(String, String)>,
}

/// Строит порядок для `targets` вместе с их зависимостями. Пустой список значит «всё».
pub fn plan<'a>(recipes: &'a [Recipe], targets: &[String]) -> Result<Plan<'a>> {
    let mut by_name = BTreeMap::new();
    for r in recipes {
        ensure!(
            by_name.insert(r.package.name.as_str(), r).is_none(),
            "два рецепта с именем {}",
            r.package.name
        );
    }
    let mut walk = Walk {
        by_name: &by_name,
        done: BTreeSet::new(),
        path: Vec::new(),
        plan: Plan {
            order: Vec::new(),
            missing: Vec::new(),
        },
    };
    if targets.is_empty() {
        for name in by_name.keys() {
            walk.visit(name)?;
        }
    } else {
        for name in targets {
            ensure!(by_name.contains_key(name.as_str()), "нет рецепта {name}");
            walk.visit(name)?;
        }
    }
    Ok(walk.plan)
}

/// Что нужно распаковать в песочницу: прямые зависимости и всё, что нужно им для работы.
pub fn build_deps<'a>(recipes: &'a [Recipe], recipe: &Recipe) -> Vec<&'a Recipe> {
    let p = &recipe.package;
    let mut queue: Vec<&str> = p
        .depends
        .iter()
        .chain(&p.makedepends)
        .map(|d| dep_name(d))
        .collect();
    let mut found = BTreeMap::new();
    while let Some(name) = queue.pop() {
        if found.contains_key(name) {
            continue;
        }
        if let Some(r) = recipes.iter().find(|r| r.package.name == name) {
            found.insert(name, r);
            queue.extend(r.package.depends.iter().map(|d| dep_name(d)));
        }
    }
    found.into_values().collect()
}

struct Walk<'a, 'b> {
    by_name: &'b BTreeMap<&'a str, &'a Recipe>,
    done: BTreeSet<String>,
    path: Vec<String>,
    plan: Plan<'a>,
}

impl Walk<'_, '_> {
    fn visit(&mut self, name: &str) -> Result<()> {
        if self.done.contains(name) {
            return Ok(());
        }
        if self.path.iter().any(|p| p == name) {
            bail!("цикл зависимостей: {} -> {name}", self.path.join(" -> "));
        }
        let recipe = self.by_name[name];
        self.path.push(name.to_owned());
        let p = &recipe.package;
        for dep in p.depends.iter().chain(&p.makedepends).map(|d| dep_name(d)) {
            if let Some(found) = self.by_name.get(dep) {
                let runtime = p.depends.iter().any(|d| dep_name(d) == dep);
                ensure!(
                    p.bootstrap || !runtime || !found.package.bootstrap,
                    "{name}: {dep} нужен только для сборки, перенеси его в makedepends"
                );
                self.visit(dep)?;
            } else {
                self.plan.missing.push((name.to_owned(), dep.to_owned()));
            }
        }
        self.path.pop();
        self.done.insert(name.to_owned());
        self.plan.order.push(recipe);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn recipe(name: &str, depends: &[&str]) -> Recipe {
        Recipe::parse(&format!(
            "[package]\nname = {name:?}\nversion = \"1\"\nrelease = 1\ndescription = \"\"\n\
             license = [\"MIT\"]\ndepends = {depends:?}\n[build]\nscript = \"true\"\n"
        ))
        .unwrap()
    }

    fn names(plan: &Plan) -> Vec<String> {
        plan.order.iter().map(|r| r.package.name.clone()).collect()
    }

    #[test]
    fn dependencies_come_first() {
        let all = [
            recipe("a", &["c"]),
            recipe("b", &[]),
            recipe("c", &["b>=1"]),
        ];
        assert_eq!(names(&plan(&all, &[]).unwrap()), ["b", "c", "a"]);
        assert_eq!(names(&plan(&all, &["c".into()]).unwrap()), ["b", "c"]);
    }

    #[test]
    fn reports_cycles_and_missing() {
        let cyclic = [recipe("a", &["b"]), recipe("b", &["a"])];
        assert!(plan(&cyclic, &[]).unwrap_err().to_string().contains("цикл"));

        let all = [recipe("a", &["glibc"])];
        let missing = plan(&all, &[]).unwrap().missing;
        assert_eq!(missing, [("a".to_owned(), "glibc".to_owned())]);
    }

    #[test]
    fn build_deps_follow_runtime_dependencies_only() {
        let mut tool = recipe("tool", &["toollib"]);
        tool.package.makedepends = vec!["compiler".into()];
        let mut app = recipe("app", &["lib"]);
        app.package.makedepends = vec!["tool".into()];
        let all = [
            app.clone(),
            tool,
            recipe("lib", &["base"]),
            recipe("base", &[]),
            recipe("toollib", &[]),
            recipe("compiler", &[]),
        ];
        let names: Vec<_> = build_deps(&all, &app)
            .iter()
            .map(|r| r.package.name.as_str())
            .collect();
        assert_eq!(names, ["base", "lib", "tool", "toollib"]);
    }

    #[test]
    fn a_system_package_cannot_need_a_build_tool_at_runtime() {
        let mut tool = recipe("tool", &[]);
        tool.package.bootstrap = true;
        assert!(plan(&[tool, recipe("a", &["tool"])], &[]).is_err());
    }

    #[test]
    fn duplicate_names_are_an_error() {
        assert!(plan(&[recipe("a", &[]), recipe("a", &[])], &[]).is_err());
    }
}
