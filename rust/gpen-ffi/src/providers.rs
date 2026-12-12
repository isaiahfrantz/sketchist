//! gpen-ffi `providers` — remote storage providers + sync (M7b).
//!
//! Thin endpoints over `gpen_storage::providers`: the UI lists the four
//! kinds, validates + persists a `ProviderConfig` in the XDG *config* dir
//! (SEC-R3-01: never inside the synced library root), activates one and runs
//! a two-way sync of the library subtree. Network I/O happens behind the
//! injected-transport seam in gpen-storage; here the live transport is used.

use std::collections::HashMap;

use flutter_rust_bridge::frb;

use gpen_storage::providers::{
    build_remote, sync_two_way, LiveTransport, ProviderConfig, ProviderKind,
};
use gpen_storage::PageStore;

/// SEC-R3-01: provider configs carry plaintext credentials, so they live in
/// the config dir (outside the synced root), 0600, atomic writes; a legacy
/// in-root `settings/providers.json` is migrated and deleted on first load.
const LEGACY_PROVIDERS_PATH: &str = "settings/providers.json";

fn providers_config_path() -> std::path::PathBuf {
    crate::library::config_dir().join("providers.json")
}

fn read_providers_file(p: &std::path::Path) -> Option<serde_json::Value> {
    let bytes = std::fs::read(p).ok()?;
    serde_json::from_slice(&bytes).ok()
}

fn write_providers_file(v: &serde_json::Value) -> Result<(), String> {
    let path = providers_config_path();
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    // atomic temp + rename so a crash never leaves half-written credentials
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_vec_pretty(v).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))
            .map_err(|e| e.to_string())?;
    }
    std::fs::rename(&tmp, &path).map_err(|e| e.to_string())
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

fn load_configs() -> (String, HashMap<String, ProviderConfig>) {
    migrate_legacy_providers_file();
    let v = read_providers_file(&providers_config_path())
        .unwrap_or_else(|| serde_json::json!({}));
    let active = v["active"].as_str().unwrap_or("local").to_string();
    let mut configs: HashMap<String, ProviderConfig> = HashMap::new();
    if let Some(obj) = v["configs"].as_object() {
        for (k, val) in obj {
            if let Ok(c) = serde_json::from_value::<ProviderConfig>(val.clone()) {
                configs.insert(k.clone(), c);
            }
        }
    }
    (active, configs)
}

fn save_configs(
    active: &str,
    configs: &HashMap<String, ProviderConfig>,
) -> Result<(), String> {
    let mut map = serde_json::Map::new();
    map.insert("active".into(), serde_json::json!(active));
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
    }
}

fn kind_of(key: &str) -> Option<ProviderKind> {
    match key {
        "local" => Some(ProviderKind::Local),
        "webdav" => Some(ProviderKind::WebDav),
        "googleDrive" => Some(ProviderKind::GoogleDrive),
        "iCloud" => Some(ProviderKind::ICloud),
        _ => None,
    }
}

/// One row of the storage picker in the UI.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct ProviderInfoDto {
    pub kind: String,
    pub label: String,
    pub configured: bool,
    pub available: bool,
    /// Non-secret connection fields for prefilling the picker (UX-R3-02);
    /// passwords/tokens never cross this DTO.
    pub url: String,
    pub user: String,
    pub folder: String,
}

/// Sync outcome for the UI.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct SyncReportDto {
    pub pushed: usize,
    pub pulled: usize,
    pub conflicts: Vec<String>,
    pub errors: Vec<String>,
}

/// All four kinds with configured/available state (capability probe included).
#[frb]
pub fn providers_list() -> Vec<ProviderInfoDto> {
    let (_, configs) = load_configs();
    let kinds = [
        ProviderKind::Local,
        ProviderKind::WebDav,
        ProviderKind::GoogleDrive,
        ProviderKind::ICloud,
    ];
    kinds
        .iter()
        .map(|k| {
            let key = kind_key(*k);
            let cfg = configs.get(key);
            let configured = cfg.map(|c| c.validate().is_ok()).unwrap_or(false);
            // `available` reports platform support (so unconfigured WebDAV and
            // Google Drive remain selectable & configurable in StorageDialog),
            // whereas Local is not a remote target and iCloud is iOS-only.
            let available = match k {
                ProviderKind::Local => false,
                ProviderKind::WebDav | ProviderKind::GoogleDrive => true,
                ProviderKind::ICloud => cfg!(target_os = "ios"),
            };
            ProviderInfoDto {
                kind: key.into(),
                label: k.label().into(),
                configured,
                available,
                url: cfg.map(|c| c.url.clone()).unwrap_or_default(),
                user: cfg.map(|c| c.user.clone()).unwrap_or_default(),
                folder: cfg.map(|c| c.folder.clone()).unwrap_or_default(),
            }
        })
        .collect()
}

/// Validate + persist one provider config and make it active. Other kinds
/// stay stored so switching back does not lose their settings.
#[frb]
pub fn providers_configure(config_json: String) -> Result<(), String> {
    let cfg: ProviderConfig =
        serde_json::from_str(&config_json).map_err(|e| format!("bad config: {e}"))?;
    cfg.validate()?;
    let key = kind_key(cfg.kind);
    let mut configs = load_configs().1;
    if cfg.kind == ProviderKind::Local {
        configs.clear();
    }
    configs.insert(key.into(), cfg);
    save_configs(key, &configs)
}

/// Activate an already-configured provider (Local needs nothing).
#[frb]
pub fn providers_set_active(kind: String) -> Result<(), String> {
    let Some(k) = kind_of(&kind) else {
        return Err(format!("unknown provider kind: {kind}"));
    };
    if k != ProviderKind::Local {
        let configs = load_configs().1;
        if !configs.contains_key(kind_key(k)) {
            return Err(format!("{} is not configured", k.label()));
        }
    }
    let (_, configs) = load_configs();
    save_configs(kind_key(k), &configs)
}

/// The active provider kind (defaults to "local").
#[frb]
pub fn providers_active() -> String {
    load_configs().0
}

/// Two-way sync of the local library against the active remote. `book_prefix`
/// narrows the sync to one subtree (e.g. `books/<id>`); empty syncs everything.
/// Note: the store lock is held for the duration (single-user sync UX).
#[frb]
pub fn providers_sync(
    book_prefix: Option<String>,
    kind: Option<String>,
) -> SyncReportDto {
    let (active, configs) = load_configs();
    // UX-R3-02: sync the explicitly requested provider when given, else the
    // active one.
    let key = kind
        .as_deref()
        .and_then(kind_of)
        .map(kind_key)
        .unwrap_or_else(|| kind_of(&active).map(kind_key).unwrap_or("local"));
    let cfg = configs
        .get(key)
        .cloned()
        .unwrap_or_else(|| ProviderConfig::blank(ProviderKind::Local));
    let mut remote = build_remote(&cfg, Box::new(LiveTransport));
    let prefix = book_prefix.unwrap_or_default();
    // PERF-R3-01: never hold the global store mutex across network I/O —
    // LocalFsStore only carries the root path, so a fresh one is cheap.
    let root = std::path::PathBuf::from(crate::library::library_root());
    let mut local = gpen_storage::LocalFsStore::new(root);
    let rep = sync_two_way(&mut local, remote.as_mut(), &prefix);
    SyncReportDto {
        pushed: rep.pushed,
        pulled: rep.pulled,
        conflicts: rep.conflicts,
        errors: rep.errors,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Share the library test config-dir override; serialize provider tests.
    fn setup() -> (std::path::PathBuf, std::sync::MutexGuard<'static, ()>) {
        let _g = crate::library::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!(
            "gpen-ffi-prov-{}",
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
        assert_eq!(list.len(), 4);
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
        let (active, configs) = load_configs();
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
}
