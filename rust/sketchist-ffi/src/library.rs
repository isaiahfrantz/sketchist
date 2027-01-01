//! sketchist-ffi `library` — the launch-flow storage surface (bookshelf).
//!
//! Storage configuration lives in the XDG config dir (`sketchist/config.json`);
//! the book library lives in a `LocalFsStore` under the configured (or XDG data
//! default) root. Endpoints are deliberately thin: list / create / delete books
//! plus the first-run storage configuration the welcome screen needs. The full
//! document open/save flow lands with the authoring-shell milestone.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

use flutter_rust_bridge::frb;

use sketchist_storage::{
    cell_doc_id, page_doc_id, BookMeta, LibraryStore, LocalFsStore, PageBackground,
    PageStore, PageVector, history::history_path, persistence::PagePersistence,
};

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
pub(crate) static TEST_LOCK: Mutex<()> = Mutex::new(());

#[cfg(test)]
pub(crate) fn set_config_dir_for_test(p: PathBuf) {
    *TEST_CONFIG_DIR.lock().unwrap_or_else(|e| e.into_inner()) = Some(p);
}

fn config_dir_for_platform(
    app: &str,
    fallback: &str,
    is_ios: bool,
    xdg_config_home: Option<&str>,
    home: Option<&str>,
) -> PathBuf {
    if is_ios {
        if let Some(h) = home.filter(|h| !h.is_empty()) {
            return PathBuf::from(h)
                .join("Library")
                .join("Application Support")
                .join(app);
        }
        return PathBuf::from(fallback);
    }
    if let Some(x) = xdg_config_home.filter(|x| !x.is_empty()) {
        return PathBuf::from(x).join(app);
    }
    if let Some(h) = home {
        return PathBuf::from(h).join(".config").join(app);
    }
    PathBuf::from(fallback)
}

fn xdg_config_dir_for(app: &str, fallback: &str) -> PathBuf {
    let xdg = std::env::var("XDG_CONFIG_HOME").ok();
    let home = std::env::var("HOME").ok();
    config_dir_for_platform(
        app,
        fallback,
        cfg!(target_os = "ios"),
        xdg.as_deref(),
        home.as_deref(),
    )
}

/// One-time automatic migration of legacy GutterPen config files
/// (`config.json`, `providers.json`, `settings.json`) into the Sketchist
/// config directory so existing libraries, shortcuts, and WebDAV/sync
/// endpoints continue working seamlessly after the rename. Preserves `0600`
/// permissions on `providers.json` and leaves the old directory untouched as a
/// backup.
fn migrate_legacy_config_dir(old_dir: &std::path::Path, new_dir: &std::path::Path) {
    if !old_dir.is_dir() {
        return;
    }
    let files = ["config.json", "providers.json", "settings.json"];
    let needs_any = files
        .iter()
        .any(|f| old_dir.join(f).is_file() && !new_dir.join(f).is_file());
    if !needs_any {
        return;
    }
    if std::fs::create_dir_all(new_dir).is_err() {
        return;
    }
    for f in files {
        let src = old_dir.join(f);
        let dst = new_dir.join(f);
        if src.is_file() && !dst.is_file() {
            if let Ok(bytes) = std::fs::read(&src) {
                let tmp = dst.with_extension("migrate.tmp");
                if std::fs::write(&tmp, &bytes).is_ok() {
                    #[cfg(unix)]
                    if f == "providers.json" {
                        use std::os::unix::fs::PermissionsExt;
                        let _ = std::fs::set_permissions(
                            &tmp,
                            std::fs::Permissions::from_mode(0o600),
                        );
                    }
                    let _ = std::fs::rename(&tmp, &dst);
                }
            }
        }
    }
}

pub(crate) fn config_dir() -> PathBuf {
    #[cfg(test)]
    {
        let guard = TEST_CONFIG_DIR.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(p) = guard.clone() {
            return p;
        }
    }
    // iOS sandbox denies custom dot-directories at the container home root;
    // Library/Application Support is the sanctioned private-data location.
    #[cfg(target_os = "ios")]
    if let Ok(h) = std::env::var("HOME") {
        return PathBuf::from(h)
            .join("Library")
            .join("Application Support")
            .join("sketchist");
    }
    let dir = xdg_config_dir_for("sketchist", ".sketchist-config");
    static MIGRATED: OnceLock<()> = OnceLock::new();
    MIGRATED.get_or_init(|| {
        let legacy = xdg_config_dir_for("gutterpen", ".gutterpen-config");
        migrate_legacy_config_dir(&legacy, &dir);
    });
    dir
}

fn config_path() -> PathBuf {
    config_dir().join("config.json")
}

fn settings_path() -> PathBuf {
    config_dir().join("settings.json")
}

fn read_settings() -> serde_json::Map<String, serde_json::Value> {
    let raw = std::fs::read_to_string(settings_path()).unwrap_or_default();
    serde_json::from_str::<serde_json::Value>(&raw)
        .ok()
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default()
}

/// All persisted app settings as a flat string map (slice H: shortcut
/// overrides live under one namespaced key).
#[frb]
pub fn app_settings_all() -> std::collections::HashMap<String, String> {
    read_settings()
        .into_iter()
        .filter_map(|(k, v)| v.as_str().map(|s| (k, s.to_string())))
        .collect()
}

/// Read one app setting (None when unset).
#[frb]
pub fn app_settings_read(key: String) -> Option<String> {
    read_settings().get(&key).and_then(|v| v.as_str()).map(String::from)
}

/// Write one app setting atomically (tmp + rename); false on IO failure.
#[frb]
pub fn app_settings_write(key: String, value: String) -> bool {
    let mut map = read_settings();
    map.insert(key, serde_json::Value::String(value));
    let dir = config_dir();
    if std::fs::create_dir_all(&dir).is_err() {
        return false;
    }
    let tmp = settings_path().with_extension("tmp");
    if std::fs::write(&tmp, serde_json::Value::Object(map).to_string()).is_err() {
        return false;
    }
    std::fs::rename(&tmp, settings_path()).is_ok()
}

fn default_root_for_platform(
    is_ios: bool,
    xdg_data_home: Option<&str>,
    home: Option<&str>,
) -> PathBuf {
    if is_ios {
        if let Some(h) = home.filter(|h| !h.is_empty()) {
            return PathBuf::from(h).join("Documents").join("Sketchist");
        }
        return PathBuf::from(".sketchist-data");
    }
    if let Some(x) = xdg_data_home.filter(|x| !x.is_empty()) {
        return PathBuf::from(x).join("sketchist");
    }
    if let Some(h) = home {
        return PathBuf::from(h).join(".local").join("share").join("sketchist");
    }
    PathBuf::from(".sketchist-data")
}

fn default_root() -> PathBuf {
    let xdg = std::env::var("XDG_DATA_HOME").ok();
    let home = std::env::var("HOME").ok();
    default_root_for_platform(cfg!(target_os = "ios"), xdg.as_deref(), home.as_deref())
}

/// Resolve a persisted `storeRoot` from `config.json`.
///
/// On iOS, reinstalling or updating an app moves its sandbox container to a new
/// random UUID (`/var/mobile/Containers/Data/Application/<NEW-UUID>`) while
/// migrating existing files (including `config.json`). Rebase any stored path
/// referencing an old container UUID onto the current `$HOME`, and fall back to
/// `$HOME/Documents/Sketchist` if a stored path lies outside the sandbox.
fn resolve_stored_root_for_platform(
    stored: &str,
    is_ios: bool,
    home: Option<&str>,
) -> PathBuf {
    let trimmed = stored.trim();
    if !is_ios {
        return PathBuf::from(trimmed);
    }
    let Some(h) = home.filter(|h| !h.is_empty()) else {
        return PathBuf::from(trimmed);
    };
    let home_path = PathBuf::from(h);
    let norm_home = strip_apple_private_prefix(h.trim_end_matches('/'));
    let norm_stored = strip_apple_private_prefix(trimmed.trim_end_matches('/'));

    let p = std::path::Path::new(trimmed);
    if !p.is_absolute() {
        let has_parent = p
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir));
        if !has_parent && !trimmed.is_empty() {
            return home_path.join(p);
        }
        return default_root_for_platform(true, None, Some(h));
    }

    if !norm_home.is_empty() && norm_stored.starts_with(&format!("{norm_home}/")) {
        return PathBuf::from(trimmed);
    }

    const MARKER: &str = "/Containers/Data/Application/";
    if let Some(pos) = norm_stored.find(MARKER) {
        let after_marker = &norm_stored[pos + MARKER.len()..];
        if let Some(slash) = after_marker.find('/') {
            let rel = after_marker[slash + 1..].trim_start_matches('/');
            let rel_path = std::path::Path::new(rel);
            let has_parent = rel_path
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir));
            if !rel.is_empty() && !has_parent {
                return home_path.join(rel_path);
            }
        }
    }

    default_root_for_platform(true, None, Some(h))
}

/// Configured store root, or the XDG data default before first configuration.
fn configured_root() -> PathBuf {
    if let Ok(bytes) = std::fs::read(config_path()) {
        if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&bytes) {
            if let Some(s) = v.get("storeRoot").and_then(|v| v.as_str()) {
                if !s.is_empty() {
                    let home = std::env::var("HOME").ok();
                    return resolve_stored_root_for_platform(
                        s,
                        cfg!(target_os = "ios"),
                        home.as_deref(),
                    );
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
pub(crate) fn library<T>(f: impl FnOnce(&mut LibraryStore) -> T) -> T {
    with_local_store(|store| {
        let mut lib = LibraryStore::new(store);
        f(&mut lib)
    })
}

/// Borrow the configured `LocalFsStore` itself (rebuilding it when the root
/// changed) — used by the page/cell endpoints and raster persistence.
pub(crate) fn with_local_store<T>(f: impl FnOnce(&mut LocalFsStore) -> T) -> T {
    let root = configured_root();
    let mut guard = cell().lock().unwrap_or_else(|e| e.into_inner());
    if guard.as_ref().map(|c| &c.root) != Some(&root) {
        *guard = Some(StoreCell {
            root: root.clone(),
            store: LocalFsStore::new(root),
        });
    }
    let c = guard.as_mut().expect("store cell just set");
    f(&mut c.store)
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
    // SEC-R3-03: refuse to point the library at system roots.
    if is_dangerous_root(&path) {
        return false;
    }
    if std::fs::create_dir_all(&path).is_err() {
        return false;
    }
    if let Some(parent) = config_path().parent() {
        if std::fs::create_dir_all(parent).is_err() {
            return false;
        }
    }
    let json = serde_json::json!({ "storeRoot": root.trim() });
    let bytes = serde_json::to_vec_pretty(&json).unwrap_or_default();
    // SEC-R3-03: atomic config write (temp + rename)
    let tmp = config_path().with_extension("json.tmp");
    if std::fs::write(&tmp, &bytes).is_err() {
        return false;
    }
    std::fs::rename(&tmp, config_path()).is_ok()
}

fn strip_apple_private_prefix(s: &str) -> &str {
    s.strip_prefix("/private")
        .filter(|rest| rest.starts_with('/'))
        .unwrap_or(s)
}

/// SEC-R3-03: system roots that must never become the library root.
/// On iOS, app sandboxes live under `/var/mobile/Containers/Data/Application/<UUID>`
/// (or `/private/var/...`), so subdirectories strictly inside `$HOME` (without
/// `..` traversal) are permitted while `/var` outside the sandbox stays denied.
fn is_dangerous_root_for_platform(
    path: &std::path::Path,
    is_ios: bool,
    home: Option<&str>,
) -> bool {
    const DENY: &[&str] = &[
        "/", "/etc", "/usr", "/bin", "/sbin", "/boot", "/sys", "/proc",
        "/dev", "/run", "/var", "/root",
    ];
    let s = path.to_string_lossy();
    if is_ios {
        let has_parent_dir = path
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir));
        if !has_parent_dir {
            if let Some(h) = home.filter(|h| !h.is_empty()) {
                let norm_home = strip_apple_private_prefix(h.trim_end_matches('/'));
                let norm_path = strip_apple_private_prefix(s.trim_end_matches('/'));
                if !norm_home.is_empty() && norm_path.starts_with(&format!("{norm_home}/")) {
                    return false;
                }
            }
        }
    }
    DENY.iter().any(|d| s == *d || s.starts_with(&format!("{d}/")))
}

fn is_dangerous_root(path: &std::path::Path) -> bool {
    let home = std::env::var("HOME").ok();
    is_dangerous_root_for_platform(path, cfg!(target_os = "ios"), home.as_deref())
}

/// Books on the shelf (LibraryStore index order).
#[frb]
pub fn library_list() -> Vec<BookMetaDto> {
    library(|l| {
        collect_orphaned_cell_documents(l);
        l.list_books()
    })
    .iter()
    .map(to_dto)
    .collect()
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

/// Rename an existing book on disk and in the shelf index; empty titles and
/// invalid book ids are refused.
#[frb]
pub fn library_rename_book(id: String, title: String) -> Option<BookMetaDto> {
    if !sketchist_storage::valid_id(&id) {
        return None;
    }
    let title = title.trim().to_string();
    if title.is_empty() {
        return None;
    }
    library(|l| {
        let mut file = l.load_book(&id)?;
        file.meta.title = title;
        l.save_book(&mut file).ok()?;
        Some(to_dto(&file.meta))
    })
}

/// Remove a book from the shelf (and its raster docs).
#[frb]
pub fn library_delete_book(id: String) -> bool {
    if !sketchist_storage::valid_id(&id) {
        return false;
    }
    library(|l| {
        l.delete_book(&id);
        let prefix = format!("{id}/");
        deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .retain(|key, _| !key.starts_with(&prefix));
    });
    true
}

/// Page reference as crossed over to Dart: id + raster doc id.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct PageRefDto {
    pub id: String,
    pub doc_id: String,
}

/// Pages of a book, in order.
#[frb]
pub fn library_pages(book_id: String) -> Vec<PageRefDto> {
    if !sketchist_storage::valid_id(&book_id) {
        return Vec::new();
    }
    library(|l| {
        let Some(file) = l.load_book(&book_id) else {
            return Vec::new();
        };
        file.page_order
            .iter()
            .map(|id| PageRefDto {
                id: id.clone(),
                doc_id: page_doc_id(&book_id, id),
            })
            .collect()
    })
}

/// Append a blank page to a book (unique id); returns its reference.
#[frb]
pub fn library_add_page(book_id: String) -> Option<PageRefDto> {
    if !sketchist_storage::valid_id(&book_id) {
        return None;
    }
    library(|l| {
        let mut file = l.load_book(&book_id)?;
        let mut n = file.page_order.len() + 1;
        let mut pid = format!("p{n}");
        while file.pages.contains_key(&pid) {
            n += 1;
            pid = format!("p{n}");
        }
        file.page_order.push(pid.clone());
        file.pages.insert(
            pid.clone(),
            PageVector {
                id: pid.clone(),
                background: PageBackground::Blank,
                cells: Vec::new(),
                objects: Vec::new(),
                setup: sketchist_storage::PageSetup {
                    gutter: 20.0,
                    border_width: 2.0,
                    border_color: sketchist_storage::default_border_color(),
                },
            },
        );
        l.save_book(&mut file).ok()?;
        Some(PageRefDto {
            id: pid.clone(),
            doc_id: page_doc_id(&book_id, &pid),
        })
    })
}

/// Drop a page from a book (raster docs are purged with the book namespace on
/// delete_book; single-page removal leaves orphan tiles until then — harmless
/// zeros under the same book prefix).
#[frb]
pub fn library_delete_page(book_id: String, page_id: String) -> bool {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return false;
    }
    // BUG-R3-06: collect cell ids BEFORE the page goes away, then purge the
    // orphaned raster trees (page + cell canvases) after the delete commits.
    let cell_ids: Vec<String> = library(|l| {
        let Some(file) = l.load_book(&book_id) else {
            return Vec::new();
        };
        file.pages
            .get(&page_id)
            .map(|p| {
                p.cells
                    .iter()
                    .filter_map(|c| c["id"].as_str().map(|s| s.to_string()))
                    .collect()
            })
            .unwrap_or_default()
    });
    let ok = library(|l| {
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        if !file.page_order.iter().any(|p| *p == page_id) {
            return false;
        }
        file.page_order.retain(|p| *p != page_id);
        file.pages.remove(&page_id);
        l.save_book(&mut file).is_ok()
    });
    if ok {
        let prefix = format!("{book_id}/{page_id}/");
        deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .retain(|key, _| !key.starts_with(&prefix));
        with_local_store(|s| {
            purge_doc_tree(s, &page_doc_id(&book_id, &page_id));
            for c in &cell_ids {
                purge_doc_tree(s, &cell_doc_id(&book_id, &page_id, c));
            }
        });
    }
    ok
}

/// BUG-R3-06: remove every key under `docs/<doc_id>/` (page/cell rasters).
fn purge_doc_tree(store: &mut dyn PageStore, doc_id: &str) {
    let prefix = format!("docs/{doc_id}/");
    for key in store.list(&prefix) {
        store.remove(&key);
    }
}

/// Remove orphaned cell documents when no session snapshot needs them.
/// During an active undo session this is deliberately a no-op; after a process
/// restart the registry is empty and stale deleted-cell trees are collected.
fn collect_orphaned_cell_documents(l: &mut LibraryStore) {
    if !deleted_cell_snapshots()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .is_empty()
    {
        return;
    }
    let books = l.list_books();
    let mut active_pages = HashSet::new();
    let mut active_cells = HashSet::new();
    let mut cell_prefixes = Vec::new();
    for meta in &books {
        let Some(file) = l.load_book(&meta.id) else {
            continue;
        };
        for page in file.pages.values() {
            active_pages.insert(page_doc_id(&meta.id, &page.id));
            cell_prefixes.push(format!("{}--{}--", meta.id, page.id));
            for cell in &page.cells {
                if let Some(cell_id) = cell.get("id").and_then(|v| v.as_str()) {
                    active_cells.insert(cell_doc_id(&meta.id, &page.id, cell_id));
                }
            }
        }
    }
    let mut orphans = HashSet::new();
    for path in l.store_mut().list("docs/") {
        let Some(doc_id) = path
            .strip_prefix("docs/")
            .and_then(|rest| rest.split('/').next())
        else {
            continue;
        };
        if active_pages.contains(doc_id) || active_cells.contains(doc_id) {
            continue;
        }
        if cell_prefixes
            .iter()
            .any(|prefix| doc_id.starts_with(prefix))
        {
            orphans.insert(doc_id.to_string());
        }
    }
    for doc_id in orphans {
        purge_doc_tree(l.store_mut(), &doc_id);
    }
}

/// Copy every file under `docs/<src_doc>/` to `docs/<dst_doc>/` (tiles + undo/redo history).
fn copy_doc_tree(store: &mut LocalFsStore, src_doc: &str, dst_doc: &str) -> Result<(), String> {
    let src_prefix = format!("docs/{src_doc}/");
    let dst_prefix = format!("docs/{dst_doc}/");
    for key in store.list(&src_prefix) {
        if let Some(rel) = key.strip_prefix(&src_prefix) {
            if let Some(bytes) = store.read(&key) {
                store.write(&format!("{dst_prefix}{rel}"), &bytes)?;
            }
        }
    }
    Ok(())
}

/// Copy one or more pages from `source_book_id` into either an existing local
/// book (`target_book_id`) or a brand-new local book (`new_book_title`).
/// Copies vector scenes (cells, objects, setup), page raster tiles, cell
/// canvas rasters, and persisted undo/redo history.
#[frb]
pub fn library_copy_pages(
    source_book_id: String,
    page_ids: Vec<String>,
    target_book_id: Option<String>,
    new_book_title: Option<String>,
) -> Result<BookMetaDto, String> {
    if !sketchist_storage::valid_id(&source_book_id) {
        return Err("Invalid source book id".into());
    }
    if page_ids.is_empty() {
        return Err("Select at least one page to copy".into());
    }
    for pid in &page_ids {
        if !sketchist_storage::valid_id(pid) {
            return Err(format!("Invalid page id: {pid}"));
        }
    }
    with_local_store(|store| {
        let src_file = LibraryStore::new(store)
            .load_book(&source_book_id)
            .ok_or_else(|| format!("Source book '{source_book_id}' not found locally"))?;

        // Collect requested source pages in order, verifying each exists.
        let mut src_pages: Vec<PageVector> = Vec::with_capacity(page_ids.len());
        for pid in &page_ids {
            let p = src_file
                .pages
                .get(pid)
                .ok_or_else(|| format!("Page '{pid}' not found in source book"))?;
            src_pages.push(p.clone());
        }

        // Load target local book OR create a brand-new local book.
        let mut dst_file = if let Some(tid) = target_book_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            if !sketchist_storage::valid_id(tid) {
                return Err("Invalid target book id".into());
            }
            LibraryStore::new(store)
                .load_book(tid)
                .ok_or_else(|| format!("Target book '{tid}' not found locally"))?
        } else {
            let title = new_book_title
                .as_deref()
                .map(str::trim)
                .unwrap_or("");
            if title.is_empty() {
                return Err("Provide a target local book or a new book title".into());
            }
            LibraryStore::new(store).create_book(title)?
        };
        let dst_book_id = dst_file.meta.id.clone();

        // Allocate fresh page ids in the destination book and copy doc trees.
        let mut doc_copies: Vec<(String, String)> = Vec::new();
        for src_page in src_pages {
            let src_pid = src_page.id.clone();
            let mut n = dst_file.page_order.len() + 1;
            let mut dst_pid = format!("p{n}");
            while dst_file.pages.contains_key(&dst_pid) {
                n += 1;
                dst_pid = format!("p{n}");
            }
            let mut cloned = src_page.clone();
            cloned.id = dst_pid.clone();
            dst_file.page_order.push(dst_pid.clone());
            dst_file.pages.insert(dst_pid.clone(), cloned);

            doc_copies.push((
                page_doc_id(&source_book_id, &src_pid),
                page_doc_id(&dst_book_id, &dst_pid),
            ));
            for cell in &src_page.cells {
                if let Some(cid) = cell.get("id").and_then(|v| v.as_str()) {
                    if sketchist_storage::valid_id(cid) {
                        doc_copies.push((
                            cell_doc_id(&source_book_id, &src_pid, cid),
                            cell_doc_id(&dst_book_id, &dst_pid, cid),
                        ));
                    }
                }
            }
        }

        for (src_doc, dst_doc) in &doc_copies {
            copy_doc_tree(store, src_doc, dst_doc)?;
        }
        LibraryStore::new(store).save_book(&mut dst_file)?;
        Ok(to_dto(&dst_file.meta))
    })
}

/// Cells on a page (vector layer) as JSON strings, in placement order;
/// Dart parses geometry for rendering and ids for the cell list.
#[frb]
pub fn library_cells(book_id: String, page_id: String) -> Vec<String> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return Vec::new();
    }
    library(|l| {
        let Some(file) = l.load_book(&book_id) else {
            return Vec::new();
        };
        file.pages
            .get(&page_id)
            .map(|p| p.cells.iter().map(|c| c.to_string()).collect())
            .unwrap_or_default()
    })
}

/// Per-page layout setup (slice J+): gutter, border thickness, and border color.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct PageSetupDto {
    pub gutter: f64,
    pub border_width: f64,
    pub border_color: String,
}

#[frb]
pub fn page_setup(book_id: String, page_id: String) -> Option<PageSetupDto> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    library(|l| {
        let file = l.load_book(&book_id)?;
        let page = file.pages.get(&page_id)?;
        Some(PageSetupDto {
            gutter: page.setup.gutter,
            border_width: page.setup.border_width,
            border_color: page.setup.border_color.clone(),
        })
    })
}

#[frb]
pub fn page_set_setup(
    book_id: String,
    page_id: String,
    gutter: f64,
    border_width: f64,
    border_color: String,
) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !gutter.is_finite()
        || !border_width.is_finite()
    {
        return false;
    }
    library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let old_gutter = page.setup.gutter;
        let new_gutter = gutter.clamp(0.0, 200.0);
        page.setup = sketchist_storage::PageSetup {
            gutter: new_gutter,
            border_width: border_width.clamp(0.0, 24.0),
            border_color: crate::cells::normalize_hex_color(&border_color),
        };
        crate::cells::reflow_page_gutter(&mut page.cells, old_gutter, new_gutter);
        l.save_book(&mut file).ok()?;
        Some(true)
    })
    .unwrap_or(false)
}

/// Next free cell index: max(count, highest numeric suffix). Ids must stay
/// unique after deletes (BUG-R3-06), so len()+1 alone collides.
pub(crate) fn next_cell_index(cells: &[serde_json::Value]) -> usize {
    let mut n = cells.len();
    for c in cells {
        if let Some(suffix) = c["id"].as_str().and_then(|s| s.strip_prefix("cell-")) {
            if let Ok(v) = suffix.parse::<usize>() {
                n = n.max(v);
            }
        }
    }
    n
}

/// Allocate an ID without reusing retained documents or pending undo snapshots.
pub(crate) fn allocate_cell_id(
    l: &mut LibraryStore,
    book_id: &str,
    page_id: &str,
    cells: &[serde_json::Value],
) -> String {
    let mut next = next_cell_index(cells);
    let prefix = format!("docs/{book_id}--{page_id}--cell-");
    for path in l.store_mut().list("docs/") {
        if let Some(rest) = path.strip_prefix(&prefix) {
            if let Ok(value) = rest.split('/').next().unwrap_or("").parse::<usize>() {
                next = next.max(value);
            }
        }
    }
    let snapshot_prefix = format!("{book_id}/{page_id}/cell-");
    for key in deleted_cell_snapshots()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .keys()
    {
        if let Some(rest) = key.strip_prefix(&snapshot_prefix) {
            if let Ok(value) = rest.parse::<usize>() {
                next = next.max(value);
            }
        }
    }
    format!("cell-{}", next + 1)
}

/// Place a default rectangular cell on a page; returns its id.
#[frb]
pub fn library_add_cell(book_id: String, page_id: String) -> Option<String> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    library(|l| {
        let mut file = l.load_book(&book_id)?;
        let idx = {
            let page = file.pages.get(&page_id)?;
            let mut next = next_cell_index(&page.cells);
            // Deleted cell documents are retained for undo. Never reuse their
            // IDs, even when the deleted cell was the highest numbered one.
            let prefix = format!("docs/{book_id}--{page_id}--cell-");
            for path in l.store_mut().list("docs/") {
                if let Some(rest) = path.strip_prefix(&prefix) {
                    if let Ok(value) = rest.split('/').next().unwrap_or("").parse::<usize>() {
                        next = next.max(value);
                    }
                }
            }
            let snapshot_prefix = format!("{book_id}/{page_id}/cell-");
            for key in deleted_cell_snapshots()
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .keys()
            {
                if let Some(rest) = key.strip_prefix(&snapshot_prefix) {
                    if let Ok(value) = rest.parse::<usize>() {
                        next = next.max(value);
                    }
                }
            }
            next
        };
        let page = file.pages.get_mut(&page_id)?;
        let id = format!("cell-{}", idx + 1);
        let slot = idx.saturating_sub(1);
        let x = 64.0 + 80.0 * (slot % 6) as f64;
        let y = 88.0 + 80.0 * ((slot / 6) as f64);
        let sj = serde_json::json!({
            "kind": "rect",
            "points": [x, y, x + 240.0, y + 180.0],
        });
        page.cells.push(serde_json::json!({
            "id": id,
            "shape": sj.clone(),
            "baseShape": sj,
        }));
        let gutter = page.setup.gutter;
        crate::cells::recompute_page_cells(&mut page.cells, gutter);
        l.save_book(&mut file).ok()?;
        Some(id)
    })
}

#[derive(Clone)]
struct DeletedCellSnapshot {
    cell: serde_json::Value,
    index: usize,
    tiles: Vec<(String, Vec<u8>)>,
    history: Option<Vec<u8>>,
}

fn deleted_cell_snapshots() -> &'static Mutex<HashMap<String, DeletedCellSnapshot>> {
    static SNAPSHOTS: OnceLock<Mutex<HashMap<String, DeletedCellSnapshot>>> = OnceLock::new();
    SNAPSHOTS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn deleted_cell_key(book_id: &str, page_id: &str, cell_id: &str) -> String {
    format!("{book_id}/{page_id}/{cell_id}")
}

/// Capture everything needed to restore a deleted cell without losing its
/// canvas. The document tree is deliberately retained until a later cleanup
/// policy; the in-memory snapshot is what makes undo possible in this session.
fn capture_deleted_cell(
    store: &dyn PageStore,
    book_id: &str,
    page_id: &str,
    cell_id: &str,
    cell: serde_json::Value,
    index: usize,
) -> Option<DeletedCellSnapshot> {
    let doc_id = cell_doc_id(book_id, page_id, cell_id);
    let prefix = format!("docs/{doc_id}/tiles/");
    let mut tiles = Vec::new();
    for path in store.list(&format!("docs/{doc_id}/tiles")) {
        if !path.starts_with(&prefix) {
            continue;
        }
        let filename = path.strip_prefix(&prefix)?;
        if filename.contains('/') {
            return None;
        }
        let key = filename.strip_suffix(".png")?;
        let (tx, ty) = sketchist_core::raster::TileGrid::parse_tile_index(key)?;
        if sketchist_core::raster::TileGrid::tile_key(tx, ty) != key {
            return None;
        }
        tiles.push((key.to_string(), store.read(&path)?));
    }
    Some(DeletedCellSnapshot {
        cell,
        index,
        tiles,
        history: store.read(&history_path(&doc_id)),
    })
}

/// Remove a cell from a page, retaining a session snapshot for undo.
#[frb]
pub fn library_delete_cell(book_id: String, page_id: String, cell_id: String) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&cell_id)
    {
        return false;
    }
    let key = deleted_cell_key(&book_id, &page_id, &cell_id);
    library(|l| {
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        let (index, cell) = {
            let Some(page) = file.pages.get(&page_id) else {
                return false;
            };
            let Some(index) = page
                .cells
                .iter()
                .position(|c| c.get("id").and_then(|v| v.as_str()) == Some(cell_id.as_str()))
            else {
                return false;
            };
            (index, page.cells[index].clone())
        };
        let Some(snapshot) = capture_deleted_cell(
            l.store_mut(),
            &book_id,
            &page_id,
            &cell_id,
            cell,
            index,
        ) else {
            return false;
        };
        let Some(page) = file.pages.get_mut(&page_id) else {
            return false;
        };
        page.cells.remove(index);
        let gutter = page.setup.gutter;
        crate::cells::recompute_page_cells(&mut page.cells, gutter);
        if l.save_book(&mut file).is_err() {
            return false;
        }
        deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(key, snapshot);
        true
    })
}

/// Restore the exact cell captured by `library_delete_cell`, including its
/// original ID, stacking position, raster tiles, and history.
#[frb]
pub fn library_restore_deleted_cell(
    book_id: String,
    page_id: String,
    cell_id: String,
) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&cell_id)
    {
        return false;
    }
    let key = deleted_cell_key(&book_id, &page_id, &cell_id);
    library(|l| {
        let Some(snapshot) = deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
            .cloned()
        else {
            return false;
        };
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        let Some(page) = file.pages.get_mut(&page_id) else {
            return false;
        };
        if page
            .cells
            .iter()
            .any(|c| c.get("id").and_then(|v| v.as_str()) == Some(cell_id.as_str()))
        {
            return false;
        }
        let index = snapshot.index.min(page.cells.len());
        page.cells.insert(index, snapshot.cell.clone());
        let gutter = page.setup.gutter;
        crate::cells::recompute_page_cells(&mut page.cells, gutter);
        let doc_id = cell_doc_id(&book_id, &page_id, &cell_id);
        {
            let store = l.store_mut();
            for (tile_key, bytes) in &snapshot.tiles {
                let Some((tx, ty)) =
                    sketchist_core::raster::TileGrid::parse_tile_index(tile_key)
                else {
                    return false;
                };
                if sketchist_core::raster::TileGrid::tile_key(tx, ty) != *tile_key {
                    return false;
                }
                if store
                    .write(&format!("docs/{doc_id}/tiles/{tile_key}.png"), bytes)
                    .is_err()
                {
                    return false;
                }
            }
            let history = history_path(&doc_id);
            if let Some(bytes) = &snapshot.history {
                if store.write(&history, bytes).is_err() {
                    return false;
                }
            } else {
                store.remove(&history);
            }
        }
        if l.save_book(&mut file).is_err() {
            return false;
        }
        deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&key);
        true
    })
}

/// Open a page's raster doc into a fresh surface (stored tiles loaded back).
#[frb]
pub fn doc_page_open(book_id: String, page_id: String) -> u32 {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return 0;
    }
    let doc = page_doc_id(&book_id, &page_id);
    let mut grid = sketchist_core::raster::TileGrid::new(
        sketchist_core::raster::PageSize {
            width: 1600,
            height: 2200,
        },
        256,
    );
    with_local_store(|store| {
        PagePersistence::load(&mut grid, store, &doc);
    });
    let surface = crate::surface::surface_insert(grid);
    if surface == 0 {
        return 0;
    }
    crate::stroke::load_history_for_surface(surface, &doc);
    surface
}

/// Persist a surface's dirty tiles (and undo/redo history) under the page's raster doc.
#[frb]
pub fn doc_page_save(surface: u32, book_id: String, page_id: String) -> bool {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return false;
    }
    let doc = page_doc_id(&book_id, &page_id);
    // Snapshot dirty tiles under the surface lock, then release it BEFORE
    // acquiring the local-store lock to prevent lock-order deadlocks.
    let pending = crate::surface::with_grid(surface, |grid| {
        // save_pending (not the upload drain set): stroke_push/page_stamp
        // drain `dirty` for Dart uploads; saves track their own pending set.
        let keys = grid.take_save_pending();
        if keys.is_empty() {
            return None;
        }
        let mut persist = PagePersistence::new(&doc);
        persist.mark_dirty(grid, &keys);
        Some(persist)
    });
    let tiles_ok = match pending {
        None => false,
        Some(None) => true,
        Some(Some(mut persist)) => with_local_store(|store| persist.save_now(store)),
    };
    if tiles_ok {
        crate::stroke::save_history_for_surface(surface, &doc);
    }
    tiles_ok
}

// -- top objects (balloons & text, M5) ---------------------------------------
//
// Objects live in `PageVector.objects` as opaque JSON (same pattern as
// cells): the storage layer never parses them; the lettering FFI endpoints
// and Dart do. Z-order is the array index (topmost = last).

/// All top objects on a page as JSON strings (z-order: bottom first).
#[frb]
pub fn library_objects(book_id: String, page_id: String) -> Vec<String> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return Vec::new();
    }
    library(|l| {
        let Some(file) = l.load_book(&book_id) else {
            return Vec::new();
        };
        let Some(page) = file.pages.get(&page_id) else {
            return Vec::new();
        };
        page.objects
            .iter()
            .map(|o| serde_json::to_string(o).unwrap_or_default())
            .collect()
    })
}

fn valid_top_object_numbers(value: &serde_json::Value) -> bool {
    const MAX_NUMBER: f64 = 100_000.0;
    for key in [
        "x", "y", "w", "h", "tailX", "tailY", "tailWidth", "fontSize",
        "gutterWidth", "borderWidth",
    ] {
        if let Some(number) = value.get(key).and_then(|v| v.as_f64()) {
            if !number.is_finite() || number.abs() > MAX_NUMBER {
                return false;
            }
        }
    }
    if let Some(width) = value.get("borderWidth").and_then(|v| v.as_f64()) {
        if !(0.0..=24.0).contains(&width) {
            return false;
        }
    }
    if let Some(size) = value.get("fontSize").and_then(|v| v.as_f64()) {
        if !(1.0..=512.0).contains(&size) {
            return false;
        }
    }
    value
        .get("content")
        .and_then(|v| v.as_str())
        .is_none_or(|text| text.len() <= 1_000_000)
}

/// Add a top object (balloon or text) to a page; returns its id.
/// `json` must carry an `"id"` and a `"kind"` ("balloon" | "text").
#[frb]
pub fn page_add_object(book_id: String, page_id: String, json: String) -> Option<String> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    let Ok(value) = serde_json::from_str::<serde_json::Value>(&json) else {
        return None;
    };
    if !valid_top_object_numbers(&value) {
        return None;
    }
    let id = value.get("id")?.as_str()?.to_string();
    if !sketchist_storage::valid_id(&id) {
        return None;
    }
    if value.get("kind").and_then(|k| k.as_str()) != Some("balloon")
        && value.get("kind").and_then(|k| k.as_str()) != Some("text")
    {
        return None;
    }
    library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        page.objects.push(value);
        l.save_book(&mut file).ok()?;
        Some(id)
    })
}

/// Replace a top object by id (whole-object update; the Dart side sends the
/// full JSON). Returns false when the id is unknown.
#[frb]
pub fn page_update_object(book_id: String, page_id: String, json: String) -> bool {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return false;
    }
    let Ok(value) = serde_json::from_str::<serde_json::Value>(&json) else {
        return false;
    };
    if !valid_top_object_numbers(&value) {
        return false;
    }
    let Some(id) = value.get("id").and_then(|v| v.as_str()).map(|s| s.to_string()) else {
        return false;
    };
    library(|l| {
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        let Some(page) = file.pages.get_mut(&page_id) else {
            return false;
        };
        let Some(slot) = page.objects.iter().position(|o| o.get("id").and_then(|v| v.as_str()) == Some(id.as_str())) else {
            return false;
        };
        page.objects[slot] = value;
        l.save_book(&mut file).is_ok()
    })
}

/// Remove a top object by id.
#[frb]
pub fn page_delete_object(book_id: String, page_id: String, object_id: String) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&object_id)
    {
        return false;
    }
    library(|l| {
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        let Some(page) = file.pages.get_mut(&page_id) else {
            return false;
        };
        let before = page.objects.len();
        page.objects
            .retain(|o| o.get("id").and_then(|v| v.as_str()) != Some(object_id.as_str()));
        if page.objects.len() == before {
            return false;
        }
        l.save_book(&mut file).is_ok()
    })
}

/// Move a top object to a new z-order index (0 = bottom, len-1 = topmost).
#[frb]
pub fn page_move_object(book_id: String, page_id: String, object_id: String, index: i32) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&object_id)
    {
        return false;
    }
    library(|l| {
        let Some(mut file) = l.load_book(&book_id) else {
            return false;
        };
        let Some(page) = file.pages.get_mut(&page_id) else {
            return false;
        };
        let Some(from) = page.objects.iter().position(|o| o.get("id").and_then(|v| v.as_str()) == Some(object_id.as_str())) else {
            return false;
        };
        let to = index.clamp(0, page.objects.len() as i32 - 1) as usize;
        if from == to {
            return true;
        }
        let obj = page.objects.remove(from);
        page.objects.insert(to, obj);
        l.save_book(&mut file).is_ok()
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn app_settings_round_trip() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let conf = std::env::temp_dir().join(format!(
            "gpen-settings-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        set_config_dir_for_test(conf.clone());
        assert!(app_settings_read("sc.undo".to_string()).is_none());
        assert!(app_settings_write("sc.undo".to_string(), "KeyZ".to_string()));
        assert_eq!(
            app_settings_read("sc.undo".to_string()).as_deref(),
            Some("KeyZ")
        );
        assert_eq!(
            app_settings_all().get("sc.undo").map(String::as_str),
            Some("KeyZ")
        );
        // second key persists alongside the first
        assert!(app_settings_write("sc.redo".to_string(), "KeyY".to_string()));
        assert_eq!(app_settings_all().len(), 2);
        let _ = std::fs::remove_dir_all(&conf);
    }

    #[test]
    fn page_setup_round_trip_with_defaults_and_clamps() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let conf = std::env::temp_dir().join(format!(
            "gpen-setup-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let root = std::env::temp_dir().join(format!("gpen-setup-root-{}", std::process::id()));
        set_config_dir_for_test(conf.clone());
        assert!(library_configure_storage(root.to_string_lossy().into_owned()));
        let book = library_create_book("Setup".to_string()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();
        let d = page_setup(book.id.clone(), page.id.clone()).unwrap();
        assert_eq!(
            (d.gutter, d.border_width, d.border_color.as_str()),
            (20.0, 2.0, "#101014"),
            "defaults"
        );
        assert!(page_set_setup(
            book.id.clone(),
            page.id.clone(),
            30.0,
            4.0,
            "#D32F2F".into()
        ));
        let d = page_setup(book.id.clone(), page.id.clone()).unwrap();
        assert_eq!(
            (d.gutter, d.border_width, d.border_color.as_str()),
            (30.0, 4.0, "#D32F2F")
        );
        // out-of-range values clamp instead of corrupting layout
        assert!(page_set_setup(
            book.id.clone(),
            page.id.clone(),
            999.0,
            -5.0,
            "bogus".into()
        ));
        let d = page_setup(book.id.clone(), page.id.clone()).unwrap();
        assert_eq!(
            (d.gutter, d.border_width, d.border_color.as_str()),
            (200.0, 0.0, "#101014")
        );
        let _ = std::fs::remove_dir_all(&conf);
        let _ = std::fs::remove_dir_all(&root);
    }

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
    fn pages_cells_and_raster_round_trip() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!("gpen-pages-{}", std::process::id()));
        let conf = std::env::temp_dir().join(format!("gpen-pages-conf-{}", std::process::id()));
        set_config_dir_for_test(conf.clone());
        assert!(library_configure_storage(root.to_string_lossy().into_owned()));
        let book = library_create_book("Pages".to_string()).expect("book");
        // new books start empty; the create flow adds the first page
        assert!(library_pages(book.id.clone()).is_empty());
        let p1 = library_add_page(book.id.clone()).expect("page 1");
        let p2 = library_add_page(book.id.clone()).expect("page 2");
        assert_eq!(p1.id, "p1");
        assert_eq!(p2.id, "p2");
        let pages = library_pages(book.id.clone());
        assert_eq!(pages.len(), 2);
        assert_eq!(pages[0].doc_id, format!("{}--p1", book.id));
        // cells live on the page vector layer
        assert!(library_cells(book.id.clone(), p1.id.clone()).is_empty());
        let c1 = library_add_cell(book.id.clone(), p1.id.clone()).expect("cell");
        let cells = library_cells(book.id.clone(), p1.id.clone());
        assert_eq!(cells.len(), 1);
        assert!(cells[0].contains(&c1), "cell json carries its id");
        assert!(library_delete_cell(book.id.clone(), p1.id.clone(), c1));
        assert!(library_cells(book.id.clone(), p1.id.clone()).is_empty());
        // raster persistence: draw on p1's doc, save, reopen
        let surface = doc_page_open(book.id.clone(), p1.id.clone());
        assert_ne!(surface, 0);
        crate::selection::page_stamp(surface, 100, 120, 10, 20, 30);
        assert!(doc_page_save(surface, book.id.clone(), p1.id.clone()));
        crate::surface::surface_close(surface);
        let surface2 = doc_page_open(book.id.clone(), p1.id.clone());
        assert_eq!(
            crate::selection::page_pixel(surface2, 100, 120),
            Some(vec![10, 20, 30, 255])
        );
        crate::surface::surface_close(surface2);
        // page removal
        assert!(library_delete_page(book.id.clone(), p2.id.clone()));
        assert_eq!(library_pages(book.id.clone()).len(), 1);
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

    /// BUG-R3-06: deleting a page purges its orphan raster trees (page +
    /// every cell canvas) instead of leaving them to ride cloud sync.
    #[test]
    fn delete_page_purges_orphan_tiles() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-lib-purge-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("B".into()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();
        let cell = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        crate::library::with_local_store(|s| {
            s.write(
                &format!("docs/{}/tiles/0,0.png", page_doc_id(&book.id, &page.id)),
                b"png",
            )
            .unwrap();
            s.write(
                &format!(
                    "docs/{}/tiles/0,0.png",
                    cell_doc_id(&book.id, &page.id, &cell)
                ),
                b"png",
            )
            .unwrap();
        });
        assert!(library_delete_page(book.id.clone(), page.id.clone()));
        let left = crate::library::with_local_store(|s| s.list("docs/"));
        assert!(left.is_empty(), "orphan tiles must go: {left:?}");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn deleted_cell_restore_preserves_identity_order_tiles_and_history() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-cell-restore-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("B".into()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();
        let c1 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        let c2 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        let doc_id = cell_doc_id(&book.id, &page.id, &c1);
        let tile_path = format!("docs/{doc_id}/tiles/0,0.png");
        let history_path = history_path(&doc_id);
        crate::library::with_local_store(|s| {
            s.write(&tile_path, b"tile-bytes").unwrap();
            s.write(&history_path, b"history-bytes").unwrap();
        });
        assert!(library_delete_cell(
            book.id.clone(),
            page.id.clone(),
            c1.clone()
        ));
        assert!(crate::library::with_local_store(|s| s.read(&tile_path).is_some()));
        assert!(library_restore_deleted_cell(
            book.id.clone(),
            page.id.clone(),
            c1.clone()
        ));
        let restored = library_cells(book.id.clone(), page.id.clone());
        let ids: Vec<String> = restored
            .iter()
            .filter_map(|j| {
                serde_json::from_str::<serde_json::Value>(j)
                    .ok()?
                    .get("id")?
                    .as_str()
                    .map(str::to_string)
            })
            .collect();
        assert_eq!(ids, vec![c1.clone(), c2.clone()]);
        crate::library::with_local_store(|s| {
            assert_eq!(s.read(&tile_path).as_deref(), Some(&b"tile-bytes"[..]));
            assert_eq!(
                s.read(&history_path).as_deref(),
                Some(&b"history-bytes"[..])
            );
        });
        assert!(library_delete_cell(
            book.id.clone(),
            page.id.clone(),
            c2.clone()
        ));
        let c3 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        assert_ne!(c3, c2, "a pending undo snapshot must not lose its ID");
        assert!(library_restore_deleted_cell(
            book.id.clone(),
            page.id.clone(),
            c2.clone()
        ));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn orphan_cell_documents_are_collected_only_without_pending_snapshots() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-cell-cleanup-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("B".into()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();
        let cell = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        let doc_id = cell_doc_id(&book.id, &page.id, &cell);
        let tile_path = format!("docs/{doc_id}/tiles/0,0.png");
        crate::library::with_local_store(|s| {
            s.write(&tile_path, b"tile").unwrap();
        });
        assert!(library_delete_cell(
            book.id.clone(),
            page.id.clone(),
            cell.clone()
        ));
        library_list();
        assert!(
            crate::library::with_local_store(|s| s.read(&tile_path).is_some()),
            "pending undo must protect the document"
        );
        // Simulate a process restart: the Dart undo stack and Rust registry
        // are both gone, so stale deleted-cell documents can be reclaimed.
        deleted_cell_snapshots()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clear();
        library_list();
        assert!(
            crate::library::with_local_store(|s| s.read(&tile_path).is_none()),
            "orphaned document should be collected after restart"
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    /// BUG-R3-06: cell ids stay unique after deletes (len()+1 collided).
    #[test]
    fn cell_ids_stay_unique_after_delete() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root =
            std::env::temp_dir().join(format!("gpen-lib-cellids-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("B".into()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();
        let c1 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        let c2 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        assert_ne!(c1, c2);
        assert!(library_delete_cell(
            book.id.clone(),
            page.id.clone(),
            c1.clone()
        ));
        let c3 = library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        assert_eq!(c3, "cell-3", "no id may be reused after a delete");
        let ids: Vec<String> = library_cells(book.id, page.id)
            .iter()
            .filter_map(|j| {
                serde_json::from_str::<serde_json::Value>(j)
                    .ok()?
                    .get("id")?
                    .as_str()
                    .map(|s| s.to_string())
            })
            .collect();
        assert_eq!(ids, vec!["cell-2".to_string(), "cell-3".to_string()]);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn rename_book_persists_and_rejects_blank() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-lib-rename-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("Old Title".into()).unwrap();
        assert!(library_rename_book(book.id.clone(), "   ".into()).is_none());
        assert!(library_rename_book("../bad".into(), "New".into()).is_none());
        let renamed = library_rename_book(book.id.clone(), "  New Title  ".into())
            .expect("rename must succeed");
        assert_eq!(renamed.title, "New Title");
        let list = library_list();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].title, "New Title");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn history_persists_across_page_close_and_reopen() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-lib-hist-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());
        let book = library_create_book("Hist".into()).unwrap();
        let page = library_add_page(book.id.clone()).unwrap();

        let s1 = doc_page_open(book.id.clone(), page.id.clone());
        let sess = crate::stroke::stroke_open(s1, "core.pen".into(), None);
        assert_ne!(sess, 0);
        crate::stroke::stroke_push(
            sess,
            vec![crate::stroke::SampleDto {
                x: 80.0,
                y: 80.0,
                t: 0.0,
                pressure: 0.8,
                pointer_kind: crate::stroke::PointerKindDto::Pen,
                buttons: 1,
                tilt_x: 0.0,
                tilt_y: 0.0,
            }],
        );
        assert!(crate::stroke::stroke_close(sess));
        assert_eq!(crate::stroke::surface_history(s1).undo, 1);
        assert!(doc_page_save(s1, book.id.clone(), page.id.clone()));
        crate::surface::surface_close(s1);

        // Reopen page: persisted undo history is restored from history.json.
        let s2 = doc_page_open(book.id.clone(), page.id.clone());
        assert_eq!(crate::stroke::surface_history(s2).undo, 1);
        let undone = crate::stroke::surface_undo(s2);
        assert!(!undone.is_empty());
        assert_eq!(crate::stroke::surface_history(s2).undo, 0);
        assert_eq!(crate::stroke::surface_history(s2).redo, 1);
        crate::surface::surface_close(s2);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn copy_pages_copies_vector_rasters_and_history_to_existing_or_new_local_book() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("gpen-lib-copypages-{nanos}"));
        set_config_dir_for_test(root.join("cfg"));
        library_configure_storage(root.to_string_lossy().into_owned());

        let src = library_create_book("Source".into()).unwrap();
        let p1 = library_add_page(src.id.clone()).unwrap();
        let p2 = library_add_page(src.id.clone()).unwrap();
        let c1 = library_add_cell(src.id.clone(), p1.id.clone()).unwrap();

        // Draw ink + create undo history on p1
        let s1 = doc_page_open(src.id.clone(), p1.id.clone());
        let sess = crate::stroke::stroke_open(s1, "core.pen".into(), None);
        crate::stroke::stroke_push(
            sess,
            vec![crate::stroke::SampleDto {
                x: 120.0,
                y: 120.0,
                t: 0.0,
                pressure: 0.8,
                pointer_kind: crate::stroke::PointerKindDto::Pen,
                buttons: 1,
                tilt_x: 0.0,
                tilt_y: 0.0,
            }],
        );
        crate::stroke::stroke_close(sess);
        assert!(doc_page_save(s1, src.id.clone(), p1.id.clone()));
        crate::surface::surface_close(s1);

        // Copy p1 + p2 into an existing local book
        let dst = library_create_book("Existing Local".into()).unwrap();
        let existing_p1 = library_add_page(dst.id.clone()).unwrap();
        assert_eq!(existing_p1.id, "p1");
        let res = library_copy_pages(
            src.id.clone(),
            vec![p1.id.clone(), p2.id.clone()],
            Some(dst.id.clone()),
            None,
        )
        .expect("copy into existing local book");
        assert_eq!(res.id, dst.id);
        let dst_pages = library_pages(dst.id.clone());
        assert_eq!(dst_pages.len(), 3, "existing p1 + 2 copied pages");
        assert_eq!(dst_pages[1].id, "p2");
        assert!(library_cells(dst.id.clone(), "p2".into())[0].contains(&c1));

        // Verify raster ink & undo history landed on dst p2
        let ds = doc_page_open(dst.id.clone(), "p2".into());
        assert_eq!(crate::stroke::surface_history(ds).undo, 1);
        let px = crate::selection::page_pixel(ds, 120, 120).unwrap();
        assert!(px[3] > 0, "copied page must preserve raster ink");
        crate::surface::surface_close(ds);

        // Copy p1 into a brand-new book
        let created = library_copy_pages(
            src.id.clone(),
            vec![p1.id.clone()],
            None,
            Some("Spinoff Book".into()),
        )
        .expect("copy into new book");
        assert_eq!(created.title, "Spinoff Book");
        assert_eq!(library_pages(created.id.clone()).len(), 1);
        let ns = doc_page_open(created.id.clone(), "p1".into());
        assert_eq!(crate::stroke::surface_history(ns).undo, 1);
        crate::surface::surface_close(ns);

        // Remote-only / non-existent target book id must be rejected
        assert!(library_copy_pages(
            src.id.clone(),
            vec![p1.id.clone()],
            Some("remote-only-book".into()),
            None,
        )
        .is_err());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn legacy_gutterpen_config_migrates_without_overwriting_existing_sketchist_files() {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let base = std::env::temp_dir().join(format!("sketchist-mig-{nanos}"));
        let old_dir = base.join("gutterpen");
        let new_dir = base.join("sketchist");
        std::fs::create_dir_all(&old_dir).unwrap();
        std::fs::write(old_dir.join("config.json"), r#"{"storeRoot":"/my/books"}"#).unwrap();
        std::fs::write(old_dir.join("providers.json"), r#"{"active":"webdav"}"#).unwrap();
        std::fs::write(old_dir.join("settings.json"), r#"{"shortcuts":"{}"}"#).unwrap();

        migrate_legacy_config_dir(&old_dir, &new_dir);
        assert_eq!(
            std::fs::read_to_string(new_dir.join("config.json")).unwrap(),
            r#"{"storeRoot":"/my/books"}"#
        );
        assert_eq!(
            std::fs::read_to_string(new_dir.join("providers.json")).unwrap(),
            r#"{"active":"webdav"}"#
        );
        assert_eq!(
            std::fs::read_to_string(new_dir.join("settings.json")).unwrap(),
            r#"{"shortcuts":"{}"}"#
        );

        // Existing Sketchist files are never clobbered on subsequent runs.
        std::fs::write(new_dir.join("config.json"), r#"{"storeRoot":"/new/books"}"#).unwrap();
        migrate_legacy_config_dir(&old_dir, &new_dir);
        assert_eq!(
            std::fs::read_to_string(new_dir.join("config.json")).unwrap(),
            r#"{"storeRoot":"/new/books"}"#
        );
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn ios_sandbox_paths_and_root_validation() {
        let ios_home = "/var/mobile/Containers/Data/Application/1111-2222";
        assert_eq!(
            config_dir_for_platform("sketchist", ".sketchist-config", true, None, Some(ios_home)),
            PathBuf::from(ios_home)
                .join("Library")
                .join("Application Support")
                .join("sketchist")
        );
        assert_eq!(
            default_root_for_platform(true, None, Some(ios_home)),
            PathBuf::from(ios_home).join("Documents").join("Sketchist")
        );

        // Desktop XDG paths remain unchanged.
        assert_eq!(
            config_dir_for_platform(
                "sketchist",
                ".sketchist-config",
                false,
                Some("/tmp/xdg"),
                Some("/home/user")
            ),
            PathBuf::from("/tmp/xdg/sketchist")
        );
        assert_eq!(
            default_root_for_platform(false, None, Some("/home/user")),
            PathBuf::from("/home/user/.local/share/sketchist")
        );

        // Subdirectories inside the iOS app sandbox are allowed (both /var and /private/var).
        let docs = PathBuf::from(ios_home).join("Documents").join("Sketchist");
        assert!(!is_dangerous_root_for_platform(&docs, true, Some(ios_home)));
        let private_docs = PathBuf::from(format!("/private{ios_home}/Documents/Sketchist"));
        assert!(!is_dangerous_root_for_platform(&private_docs, true, Some(ios_home)));

        // The read-only container root itself, parent traversals, and paths outside
        // the sandbox stay rejected on iOS.
        assert!(is_dangerous_root_for_platform(
            std::path::Path::new(ios_home),
            true,
            Some(ios_home)
        ));
        assert!(is_dangerous_root_for_platform(
            std::path::Path::new(&format!("{ios_home}/Documents/../../etc")),
            true,
            Some(ios_home)
        ));
        assert!(is_dangerous_root_for_platform(
            std::path::Path::new("/var/mobile/Containers/Data/Application/other/Documents"),
            true,
            Some(ios_home)
        ));
        assert!(is_dangerous_root_for_platform(
            std::path::Path::new("/var"),
            true,
            Some(ios_home)
        ));
        assert!(is_dangerous_root_for_platform(
            std::path::Path::new("/"),
            true,
            Some(ios_home)
        ));

        // Off iOS, /var/... stays denied.
        assert!(is_dangerous_root_for_platform(&docs, false, Some(ios_home)));
    }

    #[test]
    fn ios_container_uuid_rebasing() {
        let old_home = "/var/mobile/Containers/Data/Application/OLD-UUID-1111";
        let new_home = "/var/mobile/Containers/Data/Application/NEW-UUID-2222";

        // Old container UUID from a prior install is rebased onto current $HOME.
        assert_eq!(
            resolve_stored_root_for_platform(
                &format!("{old_home}/Documents/Sketchist"),
                true,
                Some(new_home)
            ),
            PathBuf::from(new_home).join("Documents/Sketchist")
        );
        // Works with /private prefix and custom subfolders too.
        assert_eq!(
            resolve_stored_root_for_platform(
                &format!("/private{old_home}/Documents/MyComics"),
                true,
                Some(new_home)
            ),
            PathBuf::from(new_home).join("Documents/MyComics")
        );
        // Current container path stays unchanged.
        assert_eq!(
            resolve_stored_root_for_platform(
                &format!("{new_home}/Documents/Sketchist"),
                true,
                Some(new_home)
            ),
            PathBuf::from(format!("{new_home}/Documents/Sketchist"))
        );
        // Relative stored paths resolve under current $HOME.
        assert_eq!(
            resolve_stored_root_for_platform("Documents/Sketchist", true, Some(new_home)),
            PathBuf::from(new_home).join("Documents/Sketchist")
        );
        // Paths outside the sandbox or containing `..` fall back to the writable default.
        assert_eq!(
            resolve_stored_root_for_platform("/etc/sketchist", true, Some(new_home)),
            PathBuf::from(new_home).join("Documents/Sketchist")
        );
        assert_eq!(
            resolve_stored_root_for_platform(
                &format!("{old_home}/Documents/../../etc"),
                true,
                Some(new_home)
            ),
            PathBuf::from(new_home).join("Documents/Sketchist")
        );
        // Desktop paths are returned verbatim.
        assert_eq!(
            resolve_stored_root_for_platform(
                "/home/user/Comics",
                false,
                Some("/home/user")
            ),
            PathBuf::from("/home/user/Comics")
        );
    }
}