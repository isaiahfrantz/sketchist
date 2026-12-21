//! sketchist-ffi `providers` — remote storage providers + sync (M7b).
//!
//! Thin endpoints over `sketchist_storage::providers`: the UI lists the four
//! kinds, validates + persists a `ProviderConfig` in the XDG *config* dir
//! (SEC-R3-01: never inside the synced library root), activates one and runs
//! a two-way sync of the library subtree. Network I/O happens behind the
//! injected-transport seam in sketchist-storage; here the live transport is used.

use std::collections::HashMap;

use flutter_rust_bridge::frb;

use sketchist_storage::book_sync::{
    delete_remote_copies, ensure_books_root, list_book_sync_status, list_remote_copies,
    offload_book, pull_book, push_book, BookSyncActionReport, BookSyncEntry, RemoteCopyInfo,
};
use sketchist_storage::providers::{
    build_remote, normalize_webdav_url, sync_two_way, LiveTransport, ProviderConfig, ProviderKind,
};
use sketchist_storage::PageStore;

/// SEC-R3-01: provider configs carry plaintext credentials, so they live in
/// the config dir (outside the synced root), 0600, atomic writes; a legacy
/// in-root `settings/providers.json` is migrated and deleted on first load.
const LEGACY_PROVIDERS_PATH: &str = "settings/providers.json";

fn providers_config_path() -> std::path::PathBuf {
    let dir = crate::library::config_dir();
    // SEC-TOFU-01: pin SFTP host keys next to the provider credentials
    // (every provider/sync entry point resolves this path first).
    sketchist_storage::providers::set_sftp_host_key_file(dir.join("sftp_known_hosts"));
    dir.join("providers.json")
}

fn read_providers_file(p: &std::path::Path) -> Option<serde_json::Value> {
    let bytes = std::fs::read(p).ok()?;
    serde_json::from_slice(&bytes).ok()
}

fn write_providers_file(v: &serde_json::Value) -> Result<(), String> {
    use std::io::Write;
    use std::sync::atomic::{AtomicU64, Ordering};

    let path = providers_config_path();
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);
    let tmp = path.with_extension(format!(
        "json.{}.{}.tmp",
        std::process::id(),
        TEMP_SEQ.fetch_add(1, Ordering::Relaxed)
    ));
    let write_result = (|| -> Result<(), String> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&tmp).map_err(|e| e.to_string())?;
        file.write_all(
            &serde_json::to_vec_pretty(v).map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
        Ok(())
    })();
    if let Err(error) = write_result {
        let _ = std::fs::remove_file(&tmp);
        return Err(error);
    }
    if let Err(error) = std::fs::rename(&tmp, &path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(error.to_string());
    }
    Ok(())
}

fn migrate_legacy_providers_file() {
    let path = providers_config_path();
    if path.is_file() {
        return;
    }
    let legacy =
        crate::library::with_local_store(|s| s.read(LEGACY_PROVIDERS_PATH));
    let Some(bytes) = legacy else { return };
    if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&bytes) {
        let _ = write_providers_file(&v);
    }
    crate::library::with_local_store(|s| s.remove(LEGACY_PROVIDERS_PATH));
}

fn load_configs() -> (String, Option<String>, HashMap<String, ProviderConfig>) {
    migrate_legacy_providers_file();
    let v = read_providers_file(&providers_config_path())
        .unwrap_or_else(|| serde_json::json!({}));
    let active = v["active"].as_str().unwrap_or("local").to_string();
    let sync_target = v["syncTarget"]
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "local")
        .map(String::from);
    let mut configs: HashMap<String, ProviderConfig> = HashMap::new();
    if let Some(obj) = v["configs"].as_object() {
        for (k, val) in obj {
            if let Ok(mut c) = serde_json::from_value::<ProviderConfig>(val.clone()) {
                if c.id.trim().is_empty() {
                    c.id = k.clone();
                }
                if c.name.trim().is_empty() {
                    c.name = c.kind.label().to_string();
                }
                configs.insert(k.clone(), c);
            }
        }
    }
    let valid_sync = sync_target.filter(|id| configs.contains_key(id));
    (active, valid_sync, configs)
}

fn save_configs(
    active: &str,
    sync_target: Option<&str>,
    configs: &HashMap<String, ProviderConfig>,
) -> Result<(), String> {
    let mut map = serde_json::Map::new();
    map.insert("active".into(), serde_json::json!(active));
    if let Some(st) = sync_target.filter(|s| !s.trim().is_empty() && *s != "local") {
        map.insert("syncTarget".into(), serde_json::json!(st));
    }
    let mut cvals = serde_json::Map::new();
    for (k, c) in configs {
        cvals.insert(
            k.clone(),
            serde_json::to_value(c).map_err(|e| format!("encode config: {e}"))?,
        );
    }
    map.insert("configs".into(), serde_json::Value::Object(cvals));
    write_providers_file(&serde_json::Value::Object(map))
}

fn kind_key(k: ProviderKind) -> &'static str {
    match k {
        ProviderKind::Local => "local",
        ProviderKind::WebDav => "webdav",
        ProviderKind::GoogleDrive => "googleDrive",
        ProviderKind::ICloud => "iCloud",
        ProviderKind::Sftp => "sftp",
    }
}

fn kind_of(key: &str) -> Option<ProviderKind> {
    match key {
        "local" => Some(ProviderKind::Local),
        "webdav" | "webDav" => Some(ProviderKind::WebDav),
        "googleDrive" | "gdrive" => Some(ProviderKind::GoogleDrive),
        "iCloud" | "icloud" => Some(ProviderKind::ICloud),
        "sftp" | "ssh" => Some(ProviderKind::Sftp),
        _ => None,
    }
}

fn platform_available(k: ProviderKind) -> bool {
    match k {
        ProviderKind::Local => false,
        ProviderKind::WebDav | ProviderKind::GoogleDrive | ProviderKind::Sftp => true,
        ProviderKind::ICloud => cfg!(target_os = "ios"),
    }
}

fn slug_for_endpoint(
    kind: ProviderKind,
    name: &str,
    existing: &HashMap<String, ProviderConfig>,
) -> String {
    let mut slug: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() {
                c.to_ascii_lowercase()
            } else {
                '-'
            }
        })
        .collect();
    while slug.contains("--") {
        slug = slug.replace("--", "-");
    }
    let slug = slug.trim_matches('-');
    let base = if slug.is_empty() {
        format!("{}-endpoint", kind_key(kind))
    } else {
        format!("{}-{slug}", kind_key(kind))
    };
    if !existing.contains_key(&base) && base != "local" {
        return base;
    }
    for n in 2..10_000 {
        let cand = format!("{base}-{n}");
        if !existing.contains_key(&cand) {
            return cand;
        }
    }
    format!("{base}-x")
}

/// One storage endpoint row for the picker in the UI.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct ProviderInfoDto {
    /// Unique endpoint identifier (`"local"`, `"webdav-home-nas"`, etc.).
    pub id: String,
    /// User-chosen unique display name (empty on unconfigured kind placeholders).
    pub name: String,
    pub kind: String,
    pub label: String,
    pub configured: bool,
    pub available: bool,
    /// Non-secret connection fields for prefilling the picker (UX-R3-02);
    /// passwords/tokens never cross this DTO.
    pub url: String,
    pub user: String,
    pub folder: String,
    /// True when this endpoint is designated as the book sync location (`.books/`).
    pub is_sync_target: bool,
}

/// Sync outcome for the UI.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct SyncReportDto {
    pub pushed: usize,
    pub pulled: usize,
    pub conflicts: Vec<String>,
    pub errors: Vec<String>,
    pub trace: Vec<String>,
}

/// Result of testing a storage endpoint's reachability and credentials.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct ProviderTestDto {
    pub ok: bool,
    pub message: String,
    pub trace: Vec<String>,
}

/// Local + every configured named remote endpoint + unconfigured placeholders
/// for remote kinds that have no configured endpoint yet.
#[frb]
pub fn providers_list() -> Vec<ProviderInfoDto> {
    let (_, sync_target, configs) = load_configs();
    let mut out = vec![ProviderInfoDto {
        id: "local".into(),
        name: "Local folder".into(),
        kind: "local".into(),
        label: ProviderKind::Local.label().into(),
        configured: false,
        available: false,
        url: String::new(),
        user: String::new(),
        folder: String::new(),
        is_sync_target: false,
    }];

    // Collect all configured remote endpoints sorted stably by (kind, name, id).
    let mut entries: Vec<(&String, &ProviderConfig)> = configs
        .iter()
        .filter(|(_, c)| c.kind != ProviderKind::Local)
        .collect();
    entries.sort_by(|a, b| {
        (
            kind_key(a.1.kind),
            a.1.name.to_ascii_lowercase(),
            a.0.as_str(),
        )
            .cmp(&(
                kind_key(b.1.kind),
                b.1.name.to_ascii_lowercase(),
                b.0.as_str(),
            ))
    });

    let mut seen_kinds = std::collections::HashSet::new();
    for (id, cfg) in entries {
        seen_kinds.insert(kind_key(cfg.kind));
        let display_name = if cfg.name.trim().is_empty() {
            cfg.kind.label().to_string()
        } else {
            cfg.name.clone()
        };
        let label = if display_name.eq_ignore_ascii_case(cfg.kind.label()) {
            display_name.clone()
        } else {
            format!("{display_name} ({})", cfg.kind.label())
        };
        out.push(ProviderInfoDto {
            id: id.clone(),
            name: display_name,
            kind: kind_key(cfg.kind).into(),
            label,
            configured: cfg.validate().is_ok(),
            available: platform_available(cfg.kind),
            url: cfg.sanitized_url(),
            user: cfg.user.clone(),
            folder: cfg.folder.clone(),
            is_sync_target: sync_target.as_deref() == Some(id.as_str()),
        });
    }

    // Keep an unconfigured row for any remote kind that has 0 endpoints yet so
    // the UI & legacy callers see all four kinds immediately.
    for k in [
        ProviderKind::WebDav,
        ProviderKind::GoogleDrive,
        ProviderKind::ICloud,
        ProviderKind::Sftp,
    ] {
        let key = kind_key(k);
        if seen_kinds.contains(key) {
            continue;
        }
        out.push(ProviderInfoDto {
            id: key.into(),
            name: String::new(),
            kind: key.into(),
            label: k.label().into(),
            configured: false,
            available: platform_available(k),
            url: String::new(),
            user: String::new(),
            folder: String::new(),
            is_sync_target: false,
        });
    }
    out
}

/// Validate + persist one named provider endpoint and make it active.
/// Supports multiple endpoints per kind; endpoint names must be unique
/// (case-insensitive) across all configured endpoints.
#[frb]
pub fn providers_configure(config_json: String) -> Result<(), String> {
    let mut cfg: ProviderConfig =
        serde_json::from_str(&config_json).map_err(|e| format!("bad config: {e}"))?;
    if cfg.kind == ProviderKind::WebDav {
        cfg.url = normalize_webdav_url(&cfg.url);
    }
    let (_, sync_target, mut configs) = load_configs();
    let trimmed_id = cfg.id.trim().to_string();
    // Preserve saved secrets when editing an existing endpoint and leaving
    // password / access token blank in the UI form.
    if let Some(prev) = configs.get(&trimmed_id).filter(|p| p.kind == cfg.kind) {
        if cfg.pass.is_empty() {
            cfg.pass = prev.pass.clone();
        }
        if cfg.token.is_empty() {
            cfg.token = prev.token.clone();
        }
    }
    cfg.validate()?;
    if cfg.kind == ProviderKind::Local {
        return save_configs("local", sync_target.as_deref(), &configs);
    }

    let trimmed_name = cfg.name.trim().to_string();

    let (target_id, final_name) = if trimmed_name.is_empty() {
        // Legacy callers omitting name/id default to the kind label & key.
        if !trimmed_id.is_empty() && kind_of(&trimmed_id).is_none() {
            return Err("Endpoint needs a unique name".into());
        }
        (kind_key(cfg.kind).to_string(), cfg.kind.label().to_string())
    } else {
        // Determine target id: reuse explicit id when editing an existing
        // endpoint, else mint a unique slug from (kind, name).
        let tid = if !trimmed_id.is_empty()
            && configs.contains_key(&trimmed_id)
            && configs[&trimmed_id].kind == cfg.kind
        {
            trimmed_id
        } else {
            slug_for_endpoint(cfg.kind, &trimmed_name, &configs)
        };
        // Enforce case-insensitive uniqueness of name across all OTHER endpoints.
        for (other_id, other_cfg) in &configs {
            if other_id == &tid || other_cfg.kind == ProviderKind::Local {
                continue;
            }
            if other_cfg.name.trim().eq_ignore_ascii_case(&trimmed_name) {
                return Err(format!(
                    "An endpoint named '{trimmed_name}' already exists; choose a unique name"
                ));
            }
        }
        (tid, trimmed_name)
    };

    cfg.id = target_id.clone();
    cfg.name = final_name;
    configs.insert(target_id.clone(), cfg);
    save_configs(&target_id, sync_target.as_deref(), &configs)
}

/// Probe an endpoint's reachability and credentials without saving it.
/// Preserves stored secrets when editing an existing endpoint and leaving
/// password/token blank.
#[frb]
pub fn providers_test(config_json: String) -> ProviderTestDto {
    let mut cfg: ProviderConfig = match serde_json::from_str(&config_json) {
        Ok(c) => c,
        Err(e) => {
            return ProviderTestDto {
                ok: false,
                message: format!("bad config: {e}"),
                trace: Vec::new(),
            };
        }
    };
    if cfg.kind == ProviderKind::WebDav {
        cfg.url = normalize_webdav_url(&cfg.url);
    }
    let configs = load_configs().2;
    let trimmed_id = cfg.id.trim().to_string();
    if let Some(prev) = configs.get(&trimmed_id).filter(|p| p.kind == cfg.kind) {
        if cfg.pass.is_empty() {
            cfg.pass = prev.pass.clone();
        }
        if cfg.token.is_empty() {
            cfg.token = prev.token.clone();
        }
    }
    if let Err(e) = cfg.validate() {
        return ProviderTestDto {
            ok: false,
            message: e,
            trace: Vec::new(),
        };
    }
    if cfg.kind == ProviderKind::Local {
        return ProviderTestDto {
            ok: true,
            message: "Local library folder ready".into(),
            trace: Vec::new(),
        };
    }
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let res = remote.test_write_access();
    let trace = remote.take_trace();
    match res {
        Ok(msg) => ProviderTestDto {
            ok: true,
            message: msg,
            trace,
        },
        Err(err) => ProviderTestDto {
            ok: false,
            message: err,
            trace,
        },
    }
}

/// Remove a configured remote endpoint by its unique `id`.
#[frb]
pub fn providers_delete(id: String) -> Result<(), String> {
    let (active, sync_target, mut configs) = load_configs();
    if id == "local" {
        return Err("Local folder cannot be deleted".into());
    }
    if configs.remove(&id).is_none() {
        return Err(format!("unknown endpoint: {id}"));
    }
    let next_active = if active == id {
        "local".to_string()
    } else {
        active
    };
    let next_sync = if sync_target.as_deref() == Some(id.as_str()) {
        None
    } else {
        sync_target
    };
    save_configs(&next_active, next_sync.as_deref(), &configs)
}

/// Resolve an endpoint id OR legacy provider kind key to the stored config key.
fn resolve_endpoint_key<'a>(
    target: &str,
    configs: &'a HashMap<String, ProviderConfig>,
) -> Option<&'a str> {
    if let Some((k, _)) = configs.get_key_value(target) {
        return Some(k.as_str());
    }
    let wanted_kind = kind_of(target)?;
    configs
        .iter()
        .find(|(_, c)| c.kind == wanted_kind)
        .map(|(k, _)| k.as_str())
}

/// Activate an already-configured endpoint by `id` (or legacy kind key).
#[frb]
pub fn providers_set_active(kind: String) -> Result<(), String> {
    if kind == "local" {
        let (_, sync_target, configs) = load_configs();
        return save_configs("local", sync_target.as_deref(), &configs);
    }
    let (_, sync_target, configs) = load_configs();
    if let Some(resolved) = resolve_endpoint_key(&kind, &configs) {
        let owned = resolved.to_string();
        return save_configs(&owned, sync_target.as_deref(), &configs);
    }
    if let Some(k) = kind_of(&kind) {
        return Err(format!("{} is not configured", k.label()));
    }
    Err(format!("unknown provider endpoint: {kind}"))
}

/// The active endpoint id (defaults to "local").
#[frb]
pub fn providers_active() -> String {
    load_configs().0
}

/// The designated remote book-sync endpoint id (None when unset).
#[frb]
pub fn providers_sync_target() -> Option<String> {
    load_configs().1
}

/// Designate (or clear with `None`) a configured remote endpoint as the book
/// sync location. When `create_books_dir` is true and an endpoint is selected,
/// creates the `.books/` folder on the remote host before saving.
#[frb]
pub fn providers_set_sync_target(
    id: Option<String>,
    create_books_dir: bool,
) -> ProviderTestDto {
    let (active, _, configs) = load_configs();
    let Some(raw_id) = id.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) else {
        return match save_configs(&active, None, &configs) {
            Ok(()) => ProviderTestDto {
                ok: true,
                message: "Sync location cleared".into(),
                trace: Vec::new(),
            },
            Err(e) => ProviderTestDto {
                ok: false,
                message: e,
                trace: Vec::new(),
            },
        };
    };
    if raw_id == "local" {
        return ProviderTestDto {
            ok: false,
            message: "Choose a remote storage endpoint as the sync location".into(),
            trace: Vec::new(),
        };
    }
    let Some(resolved) = resolve_endpoint_key(&raw_id, &configs).map(String::from) else {
        return ProviderTestDto {
            ok: false,
            message: format!("Unknown endpoint: {raw_id}"),
            trace: Vec::new(),
        };
    };
    let cfg = configs[&resolved].clone();
    let mut trace = Vec::new();
    if create_books_dir {
        let mut remote = build_remote(&cfg, Box::new(LiveTransport));
        match ensure_books_root(remote.as_mut()) {
            Ok(t) => trace = t,
            Err(e) => {
                trace = remote.take_trace();
                return ProviderTestDto {
                    ok: false,
                    message: format!("Could not initialize .books/ on '{}': {e}", cfg.name),
                    trace,
                };
            }
        }
    }
    match save_configs(&active, Some(&resolved), &configs) {
        Ok(()) => ProviderTestDto {
            ok: true,
            message: format!("Sync location set to '{}' (.books/ ready)", cfg.name),
            trace,
        },
        Err(e) => ProviderTestDto {
            ok: false,
            message: e,
            trace,
        },
    }
}

/// One remote copy (primary or backup) of a book in `.books/<bookId>/`.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct RemoteCopyDto {
    /// Empty string for the primary copy; non-empty id for additional copies.
    pub copy_id: String,
    pub is_primary: bool,
    pub label: String,
    pub title: String,
    pub page_count: u32,
    pub updated_at: String,
    pub modified_ms: u64,
    pub book_sha256: String,
}

/// One book's local vs remote sync status in the Home Book Sync dialog.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct BookSyncEntryDto {
    pub book_id: String,
    pub title: String,
    pub local_exists: bool,
    pub local_page_count: u32,
    pub local_updated_at: String,
    pub local_modified_ms: u64,
    pub local_sha256: String,
    pub remote_exists: bool,
    pub remote_page_count: u32,
    pub remote_updated_at: String,
    pub remote_modified_ms: u64,
    pub remote_sha256: String,
    /// One of `"inSync"`, `"localOnly"`, `"remoteOnly"`, `"localNewer"`,
    /// `"remoteNewer"`, `"diverged"`.
    pub status: String,
    pub changed_files: u32,
    pub remote_copies: Vec<RemoteCopyDto>,
}

/// Listing response for the Book Sync dialog.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct BookSyncListDto {
    pub ok: bool,
    pub target_id: String,
    pub target_label: String,
    pub books: Vec<BookSyncEntryDto>,
    pub error: String,
    pub trace: Vec<String>,
}

/// Result of a push / pull / offload / delete-remote-copies action.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct BookSyncActionDto {
    pub ok: bool,
    pub book_id: String,
    pub created_book_id: Option<String>,
    pub saved_remote_copy_id: Option<String>,
    pub files_transferred: u32,
    pub message: String,
    pub errors: Vec<String>,
    pub trace: Vec<String>,
}

/// Remote copies lookup result for the Delete Book confirmation dialog.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct RemoteCopiesListDto {
    pub has_sync_target: bool,
    pub target_label: String,
    pub copies: Vec<RemoteCopyDto>,
    pub error: String,
    pub trace: Vec<String>,
}

fn copy_to_dto(c: RemoteCopyInfo) -> RemoteCopyDto {
    RemoteCopyDto {
        copy_id: c.copy_id,
        is_primary: c.is_primary,
        label: c.label,
        title: c.title,
        page_count: c.page_count as u32,
        updated_at: c.updated_at,
        modified_ms: c.modified_ms,
        book_sha256: c.book_sha256,
    }
}

fn entry_to_dto(e: BookSyncEntry) -> BookSyncEntryDto {
    BookSyncEntryDto {
        book_id: e.book_id,
        title: e.title,
        local_exists: e.local_exists,
        local_page_count: e.local_page_count as u32,
        local_updated_at: e.local_updated_at,
        local_modified_ms: e.local_modified_ms,
        local_sha256: e.local_sha256,
        remote_exists: e.remote_exists,
        remote_page_count: e.remote_page_count as u32,
        remote_updated_at: e.remote_updated_at,
        remote_modified_ms: e.remote_modified_ms,
        remote_sha256: e.remote_sha256,
        status: e.status.as_str().to_string(),
        changed_files: e.changed_files as u32,
        remote_copies: e.remote_copies.into_iter().map(copy_to_dto).collect(),
    }
}

fn action_to_dto(r: BookSyncActionReport) -> BookSyncActionDto {
    BookSyncActionDto {
        ok: r.ok,
        book_id: r.book_id,
        created_book_id: r.created_book_id,
        saved_remote_copy_id: r.saved_remote_copy_id,
        files_transferred: r.files_transferred as u32,
        message: r.message,
        errors: r.errors,
        trace: r.trace,
    }
}

fn resolve_sync_target_cfg() -> Result<(String, String, ProviderConfig), String> {
    let (_, sync_target, configs) = load_configs();
    let Some(id) = sync_target else {
        return Err("No sync location designated. Open Storage providers and designate a remote endpoint as the sync location.".into());
    };
    let Some(cfg) = configs.get(&id).cloned() else {
        return Err(format!("Designated sync location '{id}' no longer exists"));
    };
    let label = if cfg.name.trim().is_empty() {
        cfg.kind.label().to_string()
    } else {
        format!("{} ({})", cfg.name, cfg.kind.label())
    };
    Ok((id, label, cfg))
}

/// List all known local & remote books with SHA-256 sync status against the
/// designated sync location's `.books/` directory.
#[frb]
pub fn book_sync_list() -> BookSyncListDto {
    let (target_id, target_label, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(e) => {
            return BookSyncListDto {
                ok: false,
                target_id: String::new(),
                target_label: String::new(),
                books: Vec::new(),
                error: e,
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = sketchist_storage::LocalFsStore::new(root);
    match list_book_sync_status(&mut local, remote.as_mut()) {
        Ok((entries, trace)) => BookSyncListDto {
            ok: true,
            target_id,
            target_label,
            books: entries.into_iter().map(entry_to_dto).collect(),
            error: String::new(),
            trace,
        },
        Err(e) => BookSyncListDto {
            ok: false,
            target_id,
            target_label,
            books: Vec::new(),
            error: e,
            trace: remote.take_trace(),
        },
    }
}

/// Push a local book to `.books/<book_id>/` on the designated sync host.
#[frb]
pub fn book_sync_push(book_id: String, force: bool) -> BookSyncActionDto {
    let (_, _, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(e) => {
            return BookSyncActionDto {
                ok: false,
                book_id,
                created_book_id: None,
                saved_remote_copy_id: None,
                files_transferred: 0,
                message: String::new(),
                errors: vec![e],
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = sketchist_storage::LocalFsStore::new(root);
    action_to_dto(push_book(&mut local, remote.as_mut(), &book_id, force))
}

/// Pull a book (primary or selected `copy_id`) from `.books/<book_id>/`.
/// Pass `pull_as_title: Some(title)` to pull as a brand-new local book copy.
#[frb]
pub fn book_sync_pull(
    book_id: String,
    copy_id: Option<String>,
    pull_as_title: Option<String>,
    force: bool,
) -> BookSyncActionDto {
    let (_, _, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(e) => {
            return BookSyncActionDto {
                ok: false,
                book_id,
                created_book_id: None,
                saved_remote_copy_id: None,
                files_transferred: 0,
                message: String::new(),
                errors: vec![e],
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = sketchist_storage::LocalFsStore::new(root);
    action_to_dto(pull_book(
        &mut local,
        remote.as_mut(),
        &book_id,
        copy_id.as_deref(),
        pull_as_title.as_deref(),
        force,
    ))
}

/// Offload a local book: push to designated sync host, verify SHA-256, and
/// remove the local copy.
#[frb]
pub fn book_sync_offload(book_id: String) -> BookSyncActionDto {
    let (_, _, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(e) => {
            return BookSyncActionDto {
                ok: false,
                book_id,
                created_book_id: None,
                saved_remote_copy_id: None,
                files_transferred: 0,
                message: String::new(),
                errors: vec![e],
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = sketchist_storage::LocalFsStore::new(root);
    action_to_dto(offload_book(&mut local, remote.as_mut(), &book_id))
}

/// List remote copies of `book_id` on the designated sync host (used by the
/// Delete book dialog to offer selective remote copy deletion).
#[frb]
pub fn book_sync_remote_copies(book_id: String) -> RemoteCopiesListDto {
    let (_, target_label, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(_) => {
            return RemoteCopiesListDto {
                has_sync_target: false,
                target_label: String::new(),
                copies: Vec::new(),
                error: String::new(),
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    match list_remote_copies(remote.as_mut(), &book_id) {
        Ok((copies, trace)) => RemoteCopiesListDto {
            has_sync_target: true,
            target_label,
            copies: copies.into_iter().map(copy_to_dto).collect(),
            error: String::new(),
            trace,
        },
        Err(e) => RemoteCopiesListDto {
            has_sync_target: true,
            target_label,
            copies: Vec::new(),
            error: e,
            trace: remote.take_trace(),
        },
    }
}

/// Delete zero or more selected remote copies of `book_id` from `.books/`.
#[frb]
pub fn book_sync_delete_remote_copies(
    book_id: String,
    copy_ids: Vec<String>,
) -> BookSyncActionDto {
    let (_, _, cfg) = match resolve_sync_target_cfg() {
        Ok(v) => v,
        Err(e) => {
            return BookSyncActionDto {
                ok: false,
                book_id,
                created_book_id: None,
                saved_remote_copy_id: None,
                files_transferred: 0,
                message: String::new(),
                errors: vec![e],
                trace: Vec::new(),
            };
        }
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    action_to_dto(delete_remote_copies(remote.as_mut(), &book_id, &copy_ids))
}

/// Two-way sync of the local library against the chosen endpoint `kind` (either
/// a specific endpoint `id` or legacy kind key; defaults to the active endpoint).
#[frb]
pub fn providers_sync(
    book_prefix: Option<String>,
    kind: Option<String>,
) -> SyncReportDto {
    let (active, _, configs) = load_configs();
    let target = kind.as_deref().unwrap_or(active.as_str());
    let cfg = if target == "local" {
        ProviderConfig::blank(ProviderKind::Local)
    } else if let Some(resolved) = resolve_endpoint_key(target, &configs) {
        configs
            .get(resolved)
            .cloned()
            .unwrap_or_else(|| ProviderConfig::blank(ProviderKind::Local))
    } else {
        ProviderConfig::blank(ProviderKind::Local)
    };
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let prefix = book_prefix.unwrap_or_default();
    // PERF-R3-01: never hold the global store mutex across network I/O —
    // LocalFsStore only carries the root path, so a fresh one is cheap.
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = sketchist_storage::LocalFsStore::new(root);
    let rep = sync_two_way(&mut local, remote.as_mut(), &prefix);
    SyncReportDto {
        pushed: rep.pushed,
        pulled: rep.pulled,
        conflicts: rep.conflicts,
        errors: rep.errors,
        trace: rep.trace,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Share the library test config-dir override; serialize provider tests.
    fn setup() -> (std::path::PathBuf, std::sync::MutexGuard<'static, ()>) {
        let _g = crate::library::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!(
            "sketchist-ffi-prov-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        crate::library::set_config_dir_for_test(root.join("cfg"));
        crate::library::library_configure_storage(root.to_string_lossy().into_owned());
        (root, _g)
    }

    #[test]
    fn list_offers_all_kinds_and_local_is_never_available() {
        let (root, _guard) = setup();
        let list = providers_list();
        assert_eq!(list.len(), 5); // local + webdav/gdrive/icloud/sftp placeholders
        assert_eq!(list[0].kind, "local");
        assert!(!list[0].available, "local is not a remote");
        // WebDAV & Google Drive must be available to configure even before setup.
        let dav = list.iter().find(|p| p.kind == "webdav").unwrap();
        assert!(dav.available && !dav.configured);
        let gdrive = list.iter().find(|p| p.kind == "googleDrive").unwrap();
        assert!(gdrive.available && !gdrive.configured);
        let icloud = list.iter().find(|p| p.kind == "iCloud").unwrap();
        assert_eq!(icloud.available, cfg!(target_os = "ios"));
        assert_eq!(providers_active(), "local");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn configure_validates_then_persists_and_activates() {
        let (root, _guard) = setup();
        let bad = serde_json::to_string(&ProviderConfig::blank(ProviderKind::WebDav)).unwrap();
        assert!(providers_configure(bad).is_err(), "empty url must be rejected");
        assert_eq!(providers_active(), "local");
        let mut c = ProviderConfig::blank(ProviderKind::WebDav);
        c.url = "https://nas.example/dav".into();
        c.user = "u".into();
        c.pass = "p".into();
        let json = serde_json::to_string(&c).unwrap();
        assert!(providers_configure(json).is_ok());
        assert_eq!(providers_active(), "webdav");
        let list = providers_list();
        let dav = list.iter().find(|p| p.kind == "webdav").unwrap();
        assert!(dav.configured);
        assert!(dav.available);
        let icloud = list.iter().find(|p| p.kind == "iCloud").unwrap();
        assert!(!icloud.available, "capability probe off-iOS");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn set_active_requires_configuration_except_local() {
        let (root, _guard) = setup();
        assert!(providers_set_active("webdav".into()).is_err());
        let mut c = ProviderConfig::blank(ProviderKind::GoogleDrive);
        c.token = "t".into();
        c.folder = "f".into();
        assert!(providers_configure(serde_json::to_string(&c).unwrap()).is_ok());
        assert_eq!(providers_active(), "googleDrive");
        assert!(providers_set_active("local".into()).is_ok());
        assert_eq!(providers_active(), "local");
        // drive config survived the switch back
        let list = providers_list();
        assert!(list.iter().find(|p| p.kind == "googleDrive").unwrap().configured);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn sync_with_local_active_reports_unavailable() {
        let (root, _guard) = setup();
        let rep = providers_sync(None, None);
        assert_eq!(rep.pushed, 0);
        assert_eq!(rep.errors.len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// SEC-R3-01: a legacy in-root providers.json is migrated into the
    /// config dir and deleted from the synced root on first load.
    #[test]
    fn credentials_migrate_out_of_the_synced_root() {
        let (root, _guard) = setup();
        crate::library::with_local_store(|s| {
            s.write("settings/providers.json", b"{\"active\":\"local\"}")
                .unwrap();
        });
        let (active, _, configs) = load_configs();
        assert_eq!(active, "local");
        assert!(configs.is_empty());
        assert!(
            !root.join("settings/providers.json").is_file(),
            "legacy credential file must not survive in the root"
        );
        assert!(crate::library::config_dir().join("providers.json").is_file());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// SEC-R3-03: system roots are refused as the library root.
    #[test]
    fn dangerous_roots_are_refused() {
        let (root, _guard) = setup();
        assert!(!crate::library::library_configure_storage("/".into()));
        assert!(!crate::library::library_configure_storage("/etc".into()));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn multiple_named_webdav_endpoints_enforce_unique_names_and_dav_lan_urls() {
        let (root, _guard) = setup();
        // Lowercase "webdav" kind + dav:// LAN URL (exact user screenshot scenario)
        let ep1 = serde_json::json!({
            "kind": "webdav",
            "name": "Home NAS",
            "url": "dav://192.168.1.203:30035",
            "user": "alice",
            "pass": "secret",
            "token": "",
            "folder": "",
        })
        .to_string();
        assert!(providers_configure(ep1).is_ok());

        // Second WebDAV endpoint with a distinct unique name
        let ep2 = serde_json::json!({
            "kind": "webdav",
            "name": "Work NAS",
            "url": "https://work.example/dav",
            "user": "bob",
            "pass": "pw",
            "token": "",
            "folder": "",
        })
        .to_string();
        assert!(providers_configure(ep2).is_ok());

        // Duplicate name (case-insensitive) must be rejected
        let dup = serde_json::json!({
            "kind": "webdav",
            "name": "home nas",
            "url": "https://other.example/dav",
            "user": "c",
            "pass": "d",
            "token": "",
            "folder": "",
        })
        .to_string();
        assert!(providers_configure(dup).is_err());

        let list = providers_list();
        let davs: Vec<&ProviderInfoDto> = list
            .iter()
            .filter(|p| p.kind == "webdav" && p.configured)
            .collect();
        assert_eq!(davs.len(), 2);
        assert_eq!(davs[0].name, "Home NAS");
        assert_eq!(davs[0].url, "http://192.168.1.203:30035");
        assert_eq!(davs[1].name, "Work NAS");

        // Deleting one endpoint leaves the other intact
        assert!(providers_delete(davs[1].id.clone()).is_ok());
        assert_eq!(providers_active(), "local");
        let after: Vec<ProviderInfoDto> = providers_list()
            .into_iter()
            .filter(|p| p.kind == "webdav" && p.configured)
            .collect();
        assert_eq!(after.len(), 1);
        assert_eq!(after[0].name, "Home NAS");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn designate_sync_target_persists_and_clears_on_delete() {
        let (root, _guard) = setup();
        let ep = serde_json::json!({
            "kind": "webdav",
            "name": "Sync NAS",
            "url": "dav://192.168.1.203:30035/gutterpen",
            "user": "alice",
            "pass": "secret",
            "token": "",
            "folder": "",
        })
        .to_string();
        assert!(providers_configure(ep).is_ok());
        assert_eq!(providers_sync_target(), None);

        let ep_id = providers_active();
        // Offline test: create_books_dir = false verifies config persistence
        let res = providers_set_sync_target(Some(ep_id.clone()), false);
        assert!(res.ok, "{res:?}");
        assert_eq!(providers_sync_target(), Some(ep_id.clone()));
        let list = providers_list();
        assert!(
            list.iter().any(|p| p.id == ep_id && p.is_sync_target),
            "designated endpoint must advertise is_sync_target"
        );
        // Local cannot be designated as sync location
        assert!(!providers_set_sync_target(Some("local".into()), false).ok);

        // Deleting the designated endpoint clears sync_target
        assert!(providers_delete(ep_id).is_ok());
        assert_eq!(providers_sync_target(), None);
        let _ = std::fs::remove_dir_all(&root);
    }
}
