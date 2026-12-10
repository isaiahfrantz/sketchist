//! gpen-ffi `library` — the launch-flow storage surface (bookshelf).
//!
//! Storage configuration lives in the XDG config dir (`gutterpen/config.json`);
//! the book library lives in a `LocalFsStore` under the configured (or XDG data
//! default) root. Endpoints are deliberately thin: list / create / delete books
//! plus the first-run storage configuration the welcome screen needs. The full
//! document open/save flow lands with the authoring-shell milestone.

use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

use flutter_rust_bridge::frb;

use gpen_storage::{BookMeta, LibraryStore, LocalFsStore};

/// Book metadata as crossed over to Dart (camelCase via frb).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct BookMetaDto {
    pub id: String,
    pub title: String,
    pub rtl: bool,
    pub updated_at: String,
}

fn to_dto(m: &BookMeta) -> BookMetaDto {
    BookMetaDto {
        id: m.id.clone(),
        title: m.title.clone(),
        rtl: m.rtl,
        updated_at: m.updated_at.clone(),
    }
}

/// Test-only override so tests never touch the real config dir.
#[cfg(test)]
static TEST_CONFIG_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);

/// Library tests share the config-dir override; serialize them.
#[cfg(test)]
static TEST_LOCK: Mutex<()> = Mutex::new(());

#[cfg(test)]
fn set_config_dir_for_test(p: PathBuf) {
    *TEST_CONFIG_DIR.lock().unwrap_or_else(|e| e.into_inner()) = Some(p);
}

fn config_dir() -> PathBuf {
    #[cfg(test)]
    {
        let guard = TEST_CONFIG_DIR.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(p) = guard.clone() {
            return p;
        }
    }
    if let Ok(x) = std::env::var("XDG_CONFIG_HOME") {
        if !x.is_empty() {
            return PathBuf::from(x).join("gutterpen");
        }
    }
    if let Ok(h) = std::env::var("HOME") {
        return PathBuf::from(h).join(".config").join("gutterpen");
    }
    PathBuf::from(".gutterpen-config")
}

fn config_path() -> PathBuf {
    config_dir().join("config.json")
}

fn default_root() -> PathBuf {
    if let Ok(x) = std::env::var("XDG_DATA_HOME") {
        if !x.is_empty() {
            return PathBuf::from(x).join("gutterpen");
        }
    }
    if let Ok(h) = std::env::var("HOME") {
        return PathBuf::from(h).join(".local").join("share").join("gutterpen");
    }
    PathBuf::from(".gutterpen-data")
}

/// Configured store root, or the XDG data default before first configuration.
fn configured_root() -> PathBuf {
    if let Ok(bytes) = std::fs::read(config_path()) {
        if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&bytes) {
            if let Some(s) = v.get("storeRoot").and_then(|v| v.as_str()) {
                if !s.is_empty() {
                    return PathBuf::from(s);
                }
            }
        }
    }
    default_root()
}

struct StoreCell {
    root: PathBuf,
    store: LocalFsStore,
}

fn cell() -> &'static Mutex<Option<StoreCell>> {
    static CELL: OnceLock<Mutex<Option<StoreCell>>> = OnceLock::new();
    CELL.get_or_init(|| Mutex::new(None))
}

/// Borrow a `LibraryStore` over the configured root (rebuilt when the root
/// changes so `library_configure_storage` takes effect immediately).
fn library<T>(f: impl FnOnce(&mut LibraryStore) -> T) -> T {
    let root = configured_root();
    let mut guard = cell().lock().unwrap_or_else(|e| e.into_inner());
    if guard.as_ref().map(|c| &c.root) != Some(&root) {
        *guard = Some(StoreCell {
            root: root.clone(),
            store: LocalFsStore::new(root),
        });
    }
    let c = guard.as_mut().expect("store cell just set");
    let mut lib = LibraryStore::new(&mut c.store);
    f(&mut lib)
}

/// True once the user has configured storage (welcome screen gate).
#[frb]
pub fn library_configured() -> bool {
    config_path().is_file()
}

/// XDG data default offered on the welcome screen.
#[frb]
pub fn library_default_root() -> String {
    default_root().to_string_lossy().into_owned()
}

/// Active store root (configured or default).
#[frb]
pub fn library_root() -> String {
    configured_root().to_string_lossy().into_owned()
}

/// First-run configuration: create the root and persist the config.
#[frb]
pub fn library_configure_storage(root: String) -> bool {
    if root.trim().is_empty() {
        return false;
    }
    let path = PathBuf::from(root.trim());
    if std::fs::create_dir_all(&path).is_err() {
        return false;
    }
    if let Some(parent) = config_path().parent() {
        if std::fs::create_dir_all(parent).is_err() {
            return false;
        }
    }
    let json = serde_json::json!({ "storeRoot": root.trim() });
    std::fs::write(config_path(), serde_json::to_vec_pretty(&json).unwrap_or_default()).is_ok()
}

/// Books on the shelf (LibraryStore index order).
#[frb]
pub fn library_list() -> Vec<BookMetaDto> {
    library(|l| l.list_books()).iter().map(to_dto).collect()
}

/// Create an empty book; empty titles are refused.
#[frb]
pub fn library_create_book(title: String) -> Option<BookMetaDto> {
    let title = title.trim().to_string();
    if title.is_empty() {
        return None;
    }
    library(|l| l.create_book(&title))
        .ok()
        .map(|f| to_dto(&f.meta))
}

/// Remove a book from the shelf (and its raster docs).
#[frb]
pub fn library_delete_book(id: String) -> bool {
    library(|l| l.delete_book(&id));
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn configure_then_list_create_delete_round_trip() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!("gpen-lib-{}", std::process::id()));
        let conf = std::env::temp_dir().join(format!("gpen-lib-conf-{}", std::process::id()));
        set_config_dir_for_test(conf.clone());
        assert!(!library_configured(), "fresh config dir is unconfigured");
        assert!(library_configure_storage(root.to_string_lossy().into_owned()));
        assert!(library_configured());
        assert_eq!(PathBuf::from(library_root()), root);
        assert!(library_list().is_empty());
        let book = library_create_book("Volume One".to_string()).expect("create");
        assert_eq!(book.title, "Volume One");
        let list = library_list();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].id, book.id);
        assert!(library_create_book("   ".to_string()).is_none(), "empty title refused");
        assert!(library_delete_book(book.id.clone()));
        assert!(library_list().is_empty());
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&conf);
    }

    #[test]
    fn unconfigured_falls_back_to_default_root() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let conf = std::env::temp_dir().join(format!("gpen-lib-def-{}", std::process::id()));
        set_config_dir_for_test(conf);
        assert!(!library_configured());
        assert!(!library_default_root().is_empty());
        assert_eq!(library_root(), library_default_root());
    }
}