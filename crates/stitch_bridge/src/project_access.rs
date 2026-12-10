use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock, RwLock, Weak};

use crate::operation::BridgeError;

type ProjectAccess = Arc<RwLock<()>>;

static PROJECT_ACCESS: OnceLock<Mutex<HashMap<PathBuf, Weak<RwLock<()>>>>> = OnceLock::new();

fn registry() -> &'static Mutex<HashMap<PathBuf, Weak<RwLock<()>>>> {
    PROJECT_ACCESS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Returns the process-wide access lock for one project directory.
///
/// Bridge calls execute on independent FRB workers and long-running engine
/// operations use dedicated threads. Atomic JSON replacement protects file
/// integrity, but without this lock two load-modify-save operations can still
/// overwrite one another. Writers are therefore serialized per project while
/// previews and exports take a consistent read snapshot.
pub(crate) fn for_project(project_dir: &Path) -> Result<ProjectAccess, BridgeError> {
    let key = normalized_key(project_dir);
    let mut locks = registry().lock().map_err(|_| {
        BridgeError::new(
            "projectAccessRegistryPoisoned",
            "project access registry failed",
        )
    })?;
    locks.retain(|_, entry| entry.strong_count() > 0);
    if let Some(existing) = locks.get(&key).and_then(Weak::upgrade) {
        return Ok(existing);
    }
    let access = Arc::new(RwLock::new(()));
    locks.insert(key, Arc::downgrade(&access));
    Ok(access)
}

fn normalized_key(project_dir: &Path) -> PathBuf {
    let absolute = if project_dir.is_absolute() {
        project_dir.to_path_buf()
    } else {
        std::env::current_dir()
            .unwrap_or_default()
            .join(project_dir)
    };
    if let Ok(canonical) = absolute.canonicalize() {
        return canonical;
    }

    // When `project_dir` does not exist yet (e.g. during `create_project`),
    // canonicalize the longest existing ancestor and append the normalized
    // remaining components so pre-create and post-create callers share one lock
    // even under symlinked parent directories.
    let mut existing = absolute.as_path();
    let mut suffix = Vec::new();
    while !existing.exists() {
        let Some(parent) = existing.parent() else {
            break;
        };
        if let Some(name) = existing.file_name() {
            suffix.push(name.to_os_string());
        }
        if parent == existing {
            break;
        }
        existing = parent;
    }

    let mut base = existing
        .canonicalize()
        .unwrap_or_else(|_| existing.to_path_buf());
    for part in suffix.into_iter().rev() {
        base.push(part);
    }
    lexical_normalize(&base)
}

fn lexical_normalize(path: &Path) -> PathBuf {
    let mut components = Vec::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir
                if components
                    .last()
                    .is_some_and(|last| matches!(last, Component::Normal(_))) =>
            {
                components.pop();
            }
            Component::ParentDir
                if components.last().is_some_and(|last| {
                    matches!(last, Component::RootDir | Component::Prefix(_))
                }) => {}
            other => components.push(other),
        }
    }
    let mut normalized = PathBuf::new();
    for component in components {
        normalized.push(component.as_os_str());
    }
    normalized
}

pub(crate) fn read_failed() -> BridgeError {
    BridgeError::new("projectAccessPoisoned", "project read access failed")
}

pub(crate) fn write_failed() -> BridgeError {
    BridgeError::new("projectAccessPoisoned", "project write access failed")
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use tempfile::tempdir;

    use super::*;

    #[test]
    fn equivalent_project_paths_share_one_lock() {
        let directory = tempdir().expect("temporary project");
        let direct = for_project(directory.path()).expect("direct lock");
        let with_dot = for_project(&directory.path().join(".")).expect("normalized lock");

        assert!(Arc::ptr_eq(&direct, &with_dot));
    }

    #[test]
    fn project_writes_are_exclusive_but_other_projects_remain_independent() {
        let first = tempdir().expect("first project");
        let second = tempdir().expect("second project");
        let first_access = for_project(first.path()).expect("first lock");
        let same_access = for_project(first.path()).expect("same lock");
        let second_access = for_project(second.path()).expect("second lock");

        let _write = first_access.write().expect("write lock");
        assert!(same_access.try_read().is_err());
        assert!(same_access.try_write().is_err());
        assert!(second_access.try_write().is_ok());
    }

    #[test]
    fn non_existent_project_path_shares_lock_before_and_after_creation() {
        let root = tempdir().expect("temporary root");
        let pending = root.path().join(".").join("pending-project");
        let before_create = for_project(&pending).expect("lock before creation");
        std::fs::create_dir_all(&pending).expect("create project directory");
        let after_create =
            for_project(&root.path().join("pending-project")).expect("lock after creation");

        assert!(Arc::ptr_eq(&before_create, &after_create));
    }

    #[cfg(unix)]
    #[test]
    fn non_existent_project_under_symlinked_parent_shares_lock_across_create() {
        let root = tempdir().expect("temporary root");
        let real_parent = root.path().join("real");
        std::fs::create_dir_all(&real_parent).expect("real parent");
        let link_parent = root.path().join("link");
        std::os::unix::fs::symlink(&real_parent, &link_parent).expect("parent symlink");

        let via_link = link_parent.join("new-project");
        let via_real = real_parent.join("new-project");

        let before_via_link = for_project(&via_link).expect("lock via symlink before create");
        let before_via_real = for_project(&via_real).expect("lock via real path before create");
        assert!(Arc::ptr_eq(&before_via_link, &before_via_real));

        std::fs::create_dir_all(&via_real).expect("create project");
        let after_via_link = for_project(&via_link).expect("lock via symlink after create");
        assert!(Arc::ptr_eq(&before_via_link, &after_via_link));
    }
}
