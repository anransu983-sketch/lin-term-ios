//! 迁移包读写。
//!
//! 主格式是梦盒 sshtty v22 的 SSHTTY-BACKUP v1（与 SshTermPackEntry.java 互通）：
//! `{"magic":"SSHTTY-BACKUP","v":1,"kdf":"PBKDF2WithHmacSHA256","iter":600000,
//!   "salt":b64(16B),"iv":b64(12B),"ct":b64(AES-256-GCM 密文 + 16B tag)}`，
//! 明文是 `{"servers":[…],"hostKeys":{"host:port":"<公钥 blob b64>"}}`。
//! 另外认得琳自己的旧格式 LINSSH1，以及没有 magic 的早期梦盒包（逐个试候选参数）。

use std::{collections::HashMap, num::NonZeroU32, sync::Arc};

use base64::{Engine, prelude::BASE64_STANDARD};
use ring::{
    aead::{self, AES_128_GCM, AES_256_GCM, Aad, CHACHA20_POLY1305, LessSafeKey, Nonce, UnboundKey},
    digest, pbkdf2,
    rand::{SecureRandom, SystemRandom},
};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::{CancelToken, CoreError, Result, keys::sha256_fingerprint};

const MAX_PACKAGE_BYTES: usize = 4_000_000;
const EXPORT_ITERATIONS: u32 = 600_000;
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct QuickCommand {
    pub id: String,
    pub title: String,
    pub command: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BackupServer {
    pub id: String,
    pub name: String,
    pub address: String,
    pub port: u16,
    pub user: String,
    pub bandwidth: i64,
    pub use_key: bool,
    pub password: String,
    pub private_key: String,
    pub key_passphrase: String,
    /// SHA256:… 指纹；没有记录时为空。
    pub fingerprint: String,
    /// 完整主机公钥 blob 的 base64；没有记录时为空。
    pub host_key: String,
    /// 只有琳自己的旧迁移包带快捷命令，梦盒包为 None。
    pub commands: Option<Vec<QuickCommand>>,
}

#[uniffi::export(with_foreign)]
pub trait ImportProgress: Send + Sync {
    fn report(&self, fraction: f64, text: String);
}

#[uniffi::export]
pub fn export_backup(servers: Vec<BackupServer>, passphrase: &str) -> Result<Vec<u8>> {
    if passphrase.chars().count() < 12 {
        return Err(CoreError::new("备份口令至少 12 位"));
    }
    if servers.is_empty() {
        return Err(CoreError::new("还没有保存的服务器，先添加再导出"));
    }
    let mut host_keys = Map::new();
    let rows: Vec<Value> = servers
        .iter()
        .map(|s| {
            if !s.address.is_empty() && !s.host_key.is_empty() {
                host_keys.insert(format!("{}:{}", s.address, s.port), json!(s.host_key));
            }
            json!({
                "id": s.id,
                "name": s.name,
                "host": s.address,
                "port": s.port,
                "user": s.user,
                "bw": s.bandwidth,
                "password": s.password,
                "privateKey": s.private_key,
                "keyPassphrase": s.key_passphrase,
                "authMode": if s.use_key { "key" } else { "password" },
            })
        })
        .collect();
    let mut sealed = json!({ "servers": rows, "hostKeys": host_keys }).to_string().into_bytes();

    let failed = |_| CoreError::new("加密备份失败");
    let rng = SystemRandom::new();
    let mut salt = [0; 16];
    let mut iv = [0; NONCE_LEN];
    rng.fill(&mut salt).map_err(failed)?;
    rng.fill(&mut iv).map_err(failed)?;
    let key = pbkdf2_key(pbkdf2::PBKDF2_HMAC_SHA256, EXPORT_ITERATIONS, &salt, passphrase.as_bytes());
    LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &key).map_err(failed)?)
        .seal_in_place_append_tag(Nonce::assume_unique_for_key(iv), Aad::empty(), &mut sealed)
        .map_err(failed)?;
    Ok(json!({
        "magic": "SSHTTY-BACKUP",
        "v": 1,
        "kdf": "PBKDF2WithHmacSHA256",
        "iter": EXPORT_ITERATIONS,
        "salt": BASE64_STANDARD.encode(salt),
        "iv": BASE64_STANDARD.encode(iv),
        "ct": BASE64_STANDARD.encode(sealed),
    })
    .to_string()
    .into_bytes())
}

/// 同步且耗时，调用方须放在后台线程。
#[uniffi::export]
pub fn import_backup(
    data: Vec<u8>,
    passphrase: &str,
    progress: Arc<dyn ImportProgress>,
    cancel: Arc<CancelToken>,
) -> Result<Vec<BackupServer>> {
    if data.len() > MAX_PACKAGE_BYTES {
        return Err(CoreError::new(format!("迁移包过大（{} 字节），已拒绝导入", data.len())));
    }
    if let Some(body) = data.strip_prefix(b"LINSSH1") {
        progress.report(0.3, "正在解密琳迁移包…".into());
        return import_linssh(body, passphrase);
    }
    if let Ok(Value::Object(package)) = serde_json::from_slice(&data)
        && package.get("magic").and_then(Value::as_str) == Some("SSHTTY-BACKUP")
    {
        return import_sshtty(&package, passphrase, progress.as_ref());
    }
    import_guessing(&data, passphrase, progress.as_ref(), &cancel)
}

// MARK: SSHTTY-BACKUP v1

fn import_sshtty(
    package: &Map<String, Value>,
    passphrase: &str,
    progress: &dyn ImportProgress,
) -> Result<Vec<BackupServer>> {
    let version = package.get("v").and_then(Value::as_i64).unwrap_or(0);
    if version != 1 {
        return Err(CoreError::new(format!("不支持的梦盒迁移包版本 v={version}")));
    }
    let kdf = package.get("kdf").and_then(Value::as_str).unwrap_or("PBKDF2WithHmacSHA256");
    let algorithm = if kdf.to_ascii_lowercase().contains("sha1") {
        pbkdf2::PBKDF2_HMAC_SHA1
    } else {
        pbkdf2::PBKDF2_HMAC_SHA256
    };
    let iterations = match package.get("iter") {
        Some(value) => value.as_i64().unwrap_or(0),
        None => i64::from(EXPORT_ITERATIONS),
    };
    let iterations = u32::try_from(iterations)
        .ok()
        .filter(|n| (100_000..=1_000_000).contains(n))
        .ok_or_else(|| CoreError::new(format!("梦盒迁移包迭代次数异常（iter={iterations}）")))?;
    let field = |name| package.get(name).and_then(Value::as_str).and_then(decode_base64);
    let (Some(salt), Some(iv), Some(sealed)) = (field("salt"), field("iv"), field("ct")) else {
        return Err(incomplete_package());
    };
    if !(16..=64).contains(&salt.len()) || iv.len() != NONCE_LEN || sealed.len() <= TAG_LEN {
        return Err(incomplete_package());
    }
    progress.report(0.25, format!("识别到梦盒 SSHTTY-BACKUP（{kdf}，{iterations} 次迭代）…"));
    let key = pbkdf2_key(algorithm, iterations, &salt, passphrase.as_bytes());
    progress.report(0.8, "密钥派生完成，正在校验 AES-GCM…".into());
    let plain = open(&AES_256_GCM, &key, &iv, &[], &sealed)
        .ok_or_else(|| CoreError::new("备份口令错误，或梦盒迁移包已损坏"))?;
    progress.report(0.95, "解密成功，正在导入服务器与主机指纹…".into());
    parse_store(&plain)
}

fn incomplete_package() -> CoreError {
    CoreError::new("梦盒迁移包字段不完整或已截断，请确认粘贴了完整 JSON")
}

// MARK: LINSSH1（琳终端 1.0 的格式：salt(16) + nonce(12) + 密文 + tag）

#[derive(Deserialize)]
struct LinPackage {
    hosts: Vec<LinHost>,
    addresses: HashMap<String, String>,
    secrets: HashMap<String, String>,
    #[serde(rename = "keyPassphrases")]
    key_passphrases: Option<HashMap<String, String>>,
}

#[derive(Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct LinHost {
    id: String,
    name: String,
    user: String,
    port: i64,
    use_key: bool,
    fingerprint: String,
    host_key_record: String,
    bw: i64,
    commands: Option<Vec<QuickCommand>>,
}

impl Default for LinHost {
    fn default() -> Self {
        Self {
            id: String::new(),
            name: String::new(),
            user: "root".into(),
            port: 22,
            use_key: false,
            fingerprint: String::new(),
            host_key_record: String::new(),
            bw: 1000,
            commands: None,
        }
    }
}

fn import_linssh(body: &[u8], passphrase: &str) -> Result<Vec<BackupServer>> {
    let wrong = || CoreError::new("备份口令错误，或琳迁移包已损坏");
    let (salt, rest) = body.split_at_checked(16).ok_or_else(wrong)?;
    let (nonce, sealed) = rest.split_at_checked(NONCE_LEN).ok_or_else(wrong)?;
    let mut key = [passphrase.as_bytes(), salt].concat();
    for _ in 0..100_000 {
        key = digest::digest(&digest::SHA256, &key).as_ref().to_vec();
    }
    let plain = open(&AES_256_GCM, &key, nonce, &[], sealed).ok_or_else(wrong)?;
    let package: LinPackage =
        serde_json::from_slice(&plain).map_err(|_| CoreError::new("琳迁移包内容无法识别"))?;
    let lookup = |map: &HashMap<String, String>, id: &str| map.get(id).cloned().unwrap_or_default();
    Ok(package
        .hosts
        .into_iter()
        .map(|h| {
            let secret = lookup(&package.secrets, &h.id);
            let (private_key, password) =
                if h.use_key { (secret, String::new()) } else { (String::new(), secret) };
            BackupServer {
                address: lookup(&package.addresses, &h.id),
                key_passphrase: package
                    .key_passphrases
                    .as_ref()
                    .map(|map| lookup(map, &h.id))
                    .unwrap_or_default(),
                id: h.id,
                name: h.name,
                port: valid_port(h.port),
                user: h.user,
                bandwidth: h.bw,
                use_key: h.use_key,
                password,
                private_key,
                fingerprint: h.fingerprint,
                host_key: h.host_key_record,
                commands: h.commands,
            }
        })
        .collect())
}

// MARK: 解密后的服务器列表

fn text(row: &Map<String, Value>, names: &[&str]) -> String {
    names
        .iter()
        .find_map(|name| match row.get(*name) {
            Some(Value::String(s)) if !s.is_empty() => Some(s.clone()),
            Some(Value::Number(n)) => Some(n.to_string()),
            _ => None,
        })
        .unwrap_or_default()
}

fn valid_port(port: i64) -> u16 {
    u16::try_from(port).ok().filter(|p| *p > 0).unwrap_or(22)
}

fn parse_store(plain: &[u8]) -> Result<Vec<BackupServer>> {
    let store: Value = serde_json::from_slice(plain)
        .map_err(|_| CoreError::new("解密成功但内容不是 JSON，格式待对齐"))?;
    let rows = match &store {
        Value::Array(rows) => Some(rows),
        Value::Object(map) => ["servers", "hosts", "nodes", "list", "items", "data"]
            .iter()
            .find_map(|name| map.get(*name)?.as_array()),
        _ => None,
    };
    let rows = rows
        .filter(|rows| !rows.is_empty())
        .ok_or_else(|| CoreError::new("解密成功但没找到服务器列表，字段待对齐"))?;
    let host_keys = store.get("hostKeys").and_then(Value::as_object);
    let servers: Vec<_> = rows
        .iter()
        .filter_map(Value::as_object)
        .filter_map(|row| parse_server(row, host_keys))
        .collect();
    if servers.is_empty() {
        return Err(CoreError::new("解密成功但没有有效的服务器条目"));
    }
    Ok(servers)
}

fn parse_server(
    row: &Map<String, Value>,
    host_keys: Option<&Map<String, Value>>,
) -> Option<BackupServer> {
    let trimmed = |names: &[&str]| text(row, names).trim().to_owned();
    let address = trimmed(&["host", "ip", "address", "hostname", "server"]);
    let user = trimmed(&["user", "username", "login", "account"]);
    if address.is_empty() || user.is_empty() {
        return None;
    }
    let port = valid_port(trimmed(&["port"]).parse().unwrap_or(22));
    let private_key = text(row, &["privateKey", "private_key", "key", "identity"]);
    let password = text(row, &["password", "pass", "pwd"]);
    let use_key = match text(row, &["authMode", "auth_mode", "auth"]).to_lowercase().as_str() {
        "key" | "privatekey" => !private_key.is_empty() || password.is_empty(),
        "password" => false,
        _ => !private_key.is_empty(),
    };
    let name = trimmed(&["name", "title", "remark", "label"]);
    let mut record = text(row, &["fingerprint", "hostKeyFingerprint"]);
    if record.is_empty() {
        record = host_keys
            .and_then(|keys| keys.get(&format!("{address}:{port}"))?.as_str())
            .unwrap_or_default()
            .to_owned();
    }
    let (fingerprint, host_key) = read_host_key_record(record.trim());
    Some(BackupServer {
        id: text(row, &["id"]),
        name: if name.is_empty() { address.clone() } else { name },
        address,
        port,
        user,
        bandwidth: trimmed(&["bw"]).parse().unwrap_or(1000).max(10),
        use_key,
        password,
        private_key,
        key_passphrase: text(row, &["keyPassphrase", "key_passphrase", "passphrase"]),
        fingerprint,
        host_key,
        commands: None,
    })
}

/// 梦盒存的是完整公钥 blob，偶有 SHA256: 指纹；更早的 MD5 指纹无从换算，
/// 当作没有记录，首次连接重新确认。
fn read_host_key_record(record: &str) -> (String, String) {
    if record.starts_with("SHA256:") {
        return (record.to_owned(), String::new());
    }
    // 公钥 blob 以算法名的长度（4 字节大端）开头，顺带排除 MD5 指纹和乱填的内容。
    match decode_base64(record) {
        Some(blob) if blob.starts_with(&[0, 0, 0]) => {
            (sha256_fingerprint(&blob), BASE64_STANDARD.encode(&blob))
        }
        _ => (String::new(), String::new()),
    }
}

// MARK: 没有 magic 的旧包：结构和 KDF 都要猜

struct Layout {
    salt: Vec<u8>,
    nonce: Vec<u8>,
    sealed: Vec<u8>,
}

#[derive(Clone, Copy)]
enum GuessKdf {
    Pbkdf2Sha256(u32),
    Pbkdf2Sha1(u32),
    /// log2(N)，r=8、p=1。
    Scrypt(u8),
    /// (内存 KiB, 轮数)，p=1。
    Argon2id(u32, u32),
    Sha256SaltFirst,
    Sha256PassFirst,
}

/// 60 万次优先：插件 v18 起的默认值。
const GUESS_KDFS: &[GuessKdf] = &[
    GuessKdf::Pbkdf2Sha256(600_000),
    GuessKdf::Pbkdf2Sha256(120_000),
    GuessKdf::Pbkdf2Sha256(310_000),
    GuessKdf::Pbkdf2Sha256(100_000),
    GuessKdf::Pbkdf2Sha256(60_000),
    GuessKdf::Pbkdf2Sha256(210_000),
    GuessKdf::Pbkdf2Sha256(50_000),
    GuessKdf::Pbkdf2Sha256(10_000),
    GuessKdf::Pbkdf2Sha256(1_000),
    GuessKdf::Pbkdf2Sha1(600_000),
    GuessKdf::Pbkdf2Sha1(310_000),
    GuessKdf::Pbkdf2Sha1(100_000),
    GuessKdf::Pbkdf2Sha1(60_000),
    GuessKdf::Scrypt(14),
    GuessKdf::Scrypt(15),
    GuessKdf::Scrypt(13),
    GuessKdf::Scrypt(10),
    GuessKdf::Argon2id(19_456, 2),
    GuessKdf::Argon2id(16_384, 3),
    GuessKdf::Sha256SaltFirst,
    GuessKdf::Sha256PassFirst,
];

impl GuessKdf {
    fn derive(self, passphrase: &[u8], salt: &[u8]) -> Option<Vec<u8>> {
        let sha256 = |parts: [&[u8]; 2]| {
            Some(digest::digest(&digest::SHA256, &parts.concat()).as_ref().to_vec())
        };
        match self {
            Self::Pbkdf2Sha256(n) => {
                Some(pbkdf2_key(pbkdf2::PBKDF2_HMAC_SHA256, n, salt, passphrase).to_vec())
            }
            Self::Pbkdf2Sha1(n) => {
                Some(pbkdf2_key(pbkdf2::PBKDF2_HMAC_SHA1, n, salt, passphrase).to_vec())
            }
            Self::Scrypt(log_n) => {
                let mut key = vec![0; 32];
                let params = scrypt::Params::new(log_n, 8, 1).ok()?;
                scrypt::scrypt(passphrase, salt, &params, &mut key).ok()?;
                Some(key)
            }
            Self::Argon2id(memory, passes) => {
                let mut key = vec![0; 32];
                let params = argon2::Params::new(memory, passes, 1, Some(32)).ok()?;
                argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params)
                    .hash_password_into(passphrase, salt, &mut key)
                    .ok()?;
                Some(key)
            }
            Self::Sha256SaltFirst => sha256([salt, passphrase]),
            Self::Sha256PassFirst => sha256([passphrase, salt]),
        }
    }
}

fn import_guessing(
    data: &[u8],
    passphrase: &str,
    progress: &dyn ImportProgress,
    cancel: &CancelToken,
) -> Result<Vec<BackupServer>> {
    let structure = match std::str::from_utf8(data) {
        Ok(text) if text.trim_start().starts_with('{') => "JSON 包裹",
        Ok(_) => "纯文本/base64",
        Err(_) => "原始字节",
    };
    let layouts = guess_layouts(data);
    progress.report(0.02, format!("识别结构：{structure}"));

    // Java 侧偶见把口令按 UTF-16 取字节，只配默认的 60 万次试一遍。
    let utf16 = |bytes: fn(u16) -> [u8; 2]| passphrase.encode_utf16().flat_map(bytes).collect();
    let passphrases: [(&str, Vec<u8>, &[GuessKdf]); 3] = [
        ("UTF-8", passphrase.as_bytes().to_vec(), GUESS_KDFS),
        ("UTF-16LE", utf16(u16::to_le_bytes), &GUESS_KDFS[..1]),
        ("UTF-16BE", utf16(u16::to_be_bytes), &GUESS_KDFS[..1]),
    ];
    let total = layouts.len() * passphrases.iter().map(|(_, _, kdfs)| kdfs.len()).sum::<usize>();
    let mut tried = 0;
    for (encoding, passphrase, kdfs) in &passphrases {
        for kdf in *kdfs {
            let mut derived: HashMap<&[u8], Option<Vec<u8>>> = HashMap::new();
            for layout in &layouts {
                if cancel.is_cancelled() {
                    return Err(CoreError::Cancelled);
                }
                tried += 1;
                if tried % 4 == 0 {
                    progress.report(
                        (tried as f64 / total as f64).min(0.98),
                        format!("试解密 {encoding} · 已试 {tried} 个候选"),
                    );
                }
                let key = derived
                    .entry(&layout.salt)
                    .or_insert_with(|| kdf.derive(passphrase, &layout.salt));
                if let Some(plain) = key.as_ref().and_then(|key| try_open(key, layout)) {
                    progress.report(1.0, "解密成功，正在导入".into());
                    return parse_store(&plain);
                }
            }
        }
    }
    Err(CoreError::new(format!(
        "梦盒迁移包解密失败。诊断：结构={structure}，布局 {} 种，已试 {tried} 个候选。请确认口令正确且粘贴内容完整。",
        layouts.len()
    )))
}

/// 256/128 位密钥、AES-GCM/ChaCha20-Poly1305、tag 在尾/在头、AAD 为空/为盐，都试一遍。
fn try_open(key: &[u8], layout: &Layout) -> Option<Vec<u8>> {
    let (head, tail) = layout.sealed.split_at_checked(TAG_LEN)?;
    let tag_first = [tail, head].concat();
    [&[][..], &layout.salt].iter().find_map(|aad| {
        [&layout.sealed, &tag_first].iter().find_map(|sealed| {
            [&AES_256_GCM, &CHACHA20_POLY1305, &AES_128_GCM].iter().find_map(|algorithm| {
                open(algorithm, &key[..algorithm.key_len()], &layout.nonce, aad, sealed)
            })
        })
    })
}

#[derive(Default)]
struct Blob {
    salt: Option<Vec<u8>>,
    nonce: Option<Vec<u8>>,
    sealed: Vec<u8>,
}

fn guess_layouts(data: &[u8]) -> Vec<Layout> {
    let mut layouts = Vec::new();
    let mut add = |salt: &[u8], nonce: &[u8], sealed: &[u8]| {
        layouts.push(Layout { salt: salt.into(), nonce: nonce.into(), sealed: sealed.into() });
    };
    for blob in find_blobs(data) {
        let raw = &blob.sealed[..];
        if let Some(salt) = &blob.salt {
            if let Some(nonce) = &blob.nonce {
                add(salt, nonce, raw);
            }
            add(salt, &raw[..NONCE_LEN], &raw[NONCE_LEN..]);
            continue;
        }
        for salt_len in [16, 32, 8, 24] {
            let header = salt_len + NONCE_LEN;
            if raw.len() <= header + TAG_LEN {
                continue;
            }
            // 盐 + nonce + 密文
            add(&raw[..salt_len], &raw[salt_len..header], &raw[header..]);
            // nonce + 盐 + 密文
            add(&raw[NONCE_LEN..header], &raw[..NONCE_LEN], &raw[header..]);
            // 盐 + 密文 + nonce
            let end = raw.len() - NONCE_LEN;
            add(&raw[..salt_len], &raw[end..], &raw[salt_len..end]);
        }
    }
    layouts
}

fn find_blobs(data: &[u8]) -> Vec<Blob> {
    let mut blobs: Vec<Blob> = Vec::new();
    let mut add = |blob: Blob| {
        if blob.sealed.len() > NONCE_LEN + TAG_LEN
            && blobs.iter().all(|known| known.sealed != blob.sealed)
        {
            blobs.push(blob);
        }
    };
    let Ok(source) = std::str::from_utf8(data) else {
        add(Blob { sealed: data.to_vec(), ..Blob::default() });
        return blobs;
    };
    let source = source.replace("\\/", "/");
    if let Ok(value) = serde_json::from_str::<Value>(&source) {
        let mut fields = HashMap::new();
        let mut strings = Vec::new();
        collect_strings(&value, 0, &mut fields, &mut strings);
        let field = |names: &[&str]| {
            names.iter().find_map(|name| fields.get(*name)).and_then(|s| decode_base64(s))
        };
        if let Some(sealed) = field(&[
            "ct", "data", "ciphertext", "cipher", "encrypted", "payload", "content", "blob",
            "package",
        ]) {
            add(Blob { salt: field(&["salt", "s"]), nonce: field(&["nonce", "iv", "n"]), sealed });
        }
        // 最长的 base64 字段当整包
        strings.sort_by_key(|s| std::cmp::Reverse(s.len()));
        if let Some(sealed) =
            strings.iter().filter(|s| s.len() > 100).find_map(|s| decode_base64(s))
        {
            add(Blob { sealed, ..Blob::default() });
        }
    }
    if let Some(sealed) = decode_base64(&source) {
        add(Blob { sealed, ..Blob::default() });
    }
    // 混在聊天文字里的 base64
    let is_base64 = |c: char| c.is_ascii_alphanumeric() || "+/=_-".contains(c);
    let mut runs: Vec<_> =
        source.split(|c| !is_base64(c)).filter(|run| run.len() >= 100).collect();
    runs.sort_by_key(|run| std::cmp::Reverse(run.len()));
    for sealed in runs.into_iter().take(3).filter_map(decode_base64) {
        add(Blob { sealed, ..Blob::default() });
    }
    blobs
}

fn collect_strings<'a>(
    value: &'a Value,
    depth: usize,
    fields: &mut HashMap<String, &'a str>,
    strings: &mut Vec<&'a str>,
) {
    if depth >= 6 {
        return;
    }
    match value {
        Value::String(s) => strings.push(s),
        Value::Array(items) => {
            for item in items.iter().take(200) {
                collect_strings(item, depth + 1, fields, strings);
            }
        }
        Value::Object(map) => {
            for (name, item) in map {
                if let Value::String(s) = item {
                    fields.insert(name.to_lowercase(), s);
                }
                collect_strings(item, depth + 1, fields, strings);
            }
        }
        _ => {}
    }
}

// MARK: 基础件

/// 标准或 URL 安全字母表，允许夹空白、缺补位。
fn decode_base64(text: &str) -> Option<Vec<u8>> {
    let compact: String = text
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '\\')
        .map(|c| match c {
            '-' => '+',
            '_' => '/',
            c => c,
        })
        .collect();
    let lenient = base64::engine::GeneralPurposeConfig::new()
        .with_decode_padding_mode(base64::engine::DecodePaddingMode::Indifferent);
    base64::engine::GeneralPurpose::new(&base64::alphabet::STANDARD, lenient).decode(compact).ok()
}

fn pbkdf2_key(
    algorithm: pbkdf2::Algorithm,
    iterations: u32,
    salt: &[u8],
    passphrase: &[u8],
) -> [u8; 32] {
    let iterations = NonZeroU32::new(iterations).expect("iteration counts are nonzero");
    let mut key = [0; 32];
    pbkdf2::derive(algorithm, iterations, salt, passphrase, &mut key);
    key
}

/// sealed = 密文 + 16 字节 tag。
fn open(
    algorithm: &'static aead::Algorithm,
    key: &[u8],
    nonce: &[u8],
    aad: &[u8],
    sealed: &[u8],
) -> Option<Vec<u8>> {
    let key = LessSafeKey::new(UnboundKey::new(algorithm, key).ok()?);
    let nonce = Nonce::try_assume_unique_for_key(nonce).ok()?;
    let mut buffer = sealed.to_vec();
    let length = key.open_in_place(nonce, Aad::from(aad), &mut buffer).ok()?.len();
    buffer.truncate(length);
    Some(buffer)
}
