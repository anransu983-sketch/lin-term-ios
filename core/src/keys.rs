//! 私钥解析：OpenSSH、PKCS#1、PKCS#8、SEC1，以及带 DEK-Info 的传统加密 PEM。

use aes::cipher::{BlockModeDecrypt, KeyIvInit, block_padding::Pkcs7};
use base64::{Engine, prelude::BASE64_STANDARD};
use md5::{Digest, Md5};
use russh::keys::{
    PrivateKey, PublicKeyOrCertificate, PublicKeyBase64, decode_secret_key,
    pkcs8::decode_pkcs8,
    ssh_key::{Kdf, LineEnding, private::Ed25519Keypair, private::KeypairData},
};

use crate::{CoreError, Result};

const COMMENT: &str = "lin-ios";
/// ssh-keygen 默认 16～24 轮；上限只为挡住会把手机卡死的恶意文件。
const MAX_BCRYPT_ROUNDS: u32 = 1024;

#[derive(uniffi::Record)]
pub struct GeneratedKey {
    pub private_key: String,
    pub public_key: String,
}

#[uniffi::export]
pub fn generate_ed25519() -> Result<GeneratedKey> {
    let failed = |_| CoreError::new("生成密钥失败");
    let pair = Ed25519Keypair::random(&mut russh::keys::key::safe_rng());
    let key = PrivateKey::new(KeypairData::Ed25519(pair), COMMENT).map_err(failed)?;
    Ok(GeneratedKey {
        private_key: key.to_openssh(LineEnding::LF).map_err(failed)?.to_string(),
        public_key: public_line(&key),
    })
}

/// 编辑页“查看公钥”：贴到服务器 authorized_keys 的那一行。
#[uniffi::export]
pub fn public_key_line(private_key: &str, passphrase: &str) -> Result<String> {
    Ok(public_line(&parse_private_key(private_key, passphrase)?))
}

fn public_line(key: &PrivateKey) -> String {
    let public = key.public_key();
    format!("{} {} {COMMENT}", public.algorithm().as_str(), public.public_key_base64())
}

/// (SHA256:… 指纹, 公钥 wire blob 的 base64)，与 ssh-keygen -lf 和梦盒的 hostKeys 记录一致。
pub(crate) fn host_key_identity(key: &PublicKeyOrCertificate) -> Option<(String, String)> {
    match key {
        PublicKeyOrCertificate::PublicKey { key, .. } => {
            let blob = key.public_key_bytes();
            Some((sha256_fingerprint(&blob), BASE64_STANDARD.encode(&blob)))
        }
        // 没有向服务器声明支持主机证书，正常不会出现。
        PublicKeyOrCertificate::Certificate(_) => None,
    }
}

pub(crate) fn sha256_fingerprint(blob: &[u8]) -> String {
    let digest = ring::digest::digest(&ring::digest::SHA256, blob);
    let text = BASE64_STANDARD.encode(digest);
    format!("SHA256:{}", text.trim_end_matches('='))
}

struct Pem {
    label: String,
    der: Vec<u8>,
    dek_info: Option<String>,
}

/// 容忍粘贴带来的缩进、空行和 CRLF；只取第一个块。
fn read_pem(text: &str) -> Result<Pem> {
    let unsupported =
        || CoreError::new("私钥格式不支持（未找到有效的 -----BEGIN ... PRIVATE KEY----- 块）");
    let mut lines = text.split(['\r', '\n']).map(str::trim);
    let label = lines
        .find_map(|line| line.strip_prefix("-----BEGIN ")?.strip_suffix("-----"))
        .filter(|label| !label.is_empty())
        .ok_or_else(unsupported)?
        .to_owned();
    let mut body = String::new();
    let mut dek_info = None;
    for line in lines.take_while(|line| !line.starts_with("-----END ")) {
        match line.split_once(':') {
            Some((name, value)) if name.eq_ignore_ascii_case("DEK-Info") => {
                dek_info = Some(value.trim().to_owned());
            }
            Some(_) => {}
            None => body.extend(line.chars().filter(|c| !c.is_whitespace())),
        }
    }
    if body.is_empty() {
        return Err(unsupported());
    }
    let der = BASE64_STANDARD
        .decode(body)
        .map_err(|_| CoreError::new("私钥 Base64 内容损坏，请重新粘贴或导入"))?;
    Ok(Pem { label, der, dek_info })
}

pub(crate) fn parse_private_key(text: &str, passphrase: &str) -> Result<PrivateKey> {
    let pem = read_pem(text)?;
    match pem.label.as_str() {
        "OPENSSH PRIVATE KEY" => parse_openssh(&pem.der, passphrase),
        "RSA PRIVATE KEY" | "EC PRIVATE KEY" | "PRIVATE KEY" => {
            let encrypted = pem.dek_info.is_some();
            let der = match &pem.dek_info {
                Some(info) => decrypt_legacy(&pem.der, info, passphrase)?,
                None => pem.der,
            };
            let parsed = if pem.label == "RSA PRIVATE KEY" {
                // russh 只公开了 PEM 入口，解密后的 PKCS#1 重新套一层壳交给它。
                decode_secret_key(
                    &format!(
                        "-----BEGIN RSA PRIVATE KEY-----\n{}\n-----END RSA PRIVATE KEY-----\n",
                        BASE64_STANDARD.encode(&der)
                    ),
                    None,
                )
            } else {
                decode_pkcs8(&der, None)
            };
            parsed.map_err(|_| {
                CoreError::new(if encrypted {
                    "私钥解析失败（私钥口令可能不对）"
                } else {
                    "私钥解析失败，请确认私钥完整（支持 Ed25519 / RSA / ECDSA P-256/384/521）"
                })
            })
        }
        "ENCRYPTED PRIVATE KEY" => {
            require_passphrase(passphrase)?;
            decode_pkcs8(&pem.der, Some(passphrase.as_bytes()))
                .map_err(|_| CoreError::new("私钥解析失败（私钥口令不对或加密算法不支持）"))
        }
        other => Err(CoreError::new(format!("私钥格式不支持（{other}）"))),
    }
}

fn require_passphrase(passphrase: &str) -> Result<()> {
    if passphrase.is_empty() {
        return Err(CoreError::new("私钥已加密，请在编辑服务器里填写私钥口令"));
    }
    Ok(())
}

fn parse_openssh(der: &[u8], passphrase: &str) -> Result<PrivateKey> {
    let key = PrivateKey::from_bytes(der)
        .map_err(|_| CoreError::new("私钥解析失败，请确认私钥完整，且是 Ed25519/RSA/ECDSA"))?;
    if !key.is_encrypted() {
        return Ok(key);
    }
    require_passphrase(passphrase)?;
    if matches!(key.kdf(), Kdf::Bcrypt { rounds, .. } if *rounds > MAX_BCRYPT_ROUNDS) {
        return Err(CoreError::new("私钥的加密轮数过高，已拒绝解析"));
    }
    key.decrypt(passphrase)
        .map_err(|_| CoreError::new("私钥解析失败（私钥口令不对或加密算法不支持）"))
}

/// OpenSSL 传统 PEM 加密：密钥由 MD5(前一段 + 口令 + IV 前 8 字节) 迭代得到。
fn decrypt_legacy(data: &[u8], dek_info: &str, passphrase: &str) -> Result<Vec<u8>> {
    require_passphrase(passphrase)?;
    let bad_header = || CoreError::new("加密私钥头 DEK-Info 格式无效");
    let (cipher, iv) = dek_info.split_once(',').ok_or_else(bad_header)?;
    let iv = decode_hex(iv.trim()).filter(|iv| iv.len() >= 8).ok_or_else(bad_header)?;
    let cipher = cipher.trim().to_ascii_uppercase();
    let key_len = match cipher.as_str() {
        "AES-128-CBC" => 16,
        "AES-192-CBC" | "DES-EDE3-CBC" => 24,
        "AES-256-CBC" => 32,
        _ => return Err(CoreError::new(format!("不支持的传统 PEM 加密算法：{cipher}"))),
    };
    let mut key = Vec::new();
    let mut previous = Vec::new();
    while key.len() < key_len {
        let digest = Md5::new()
            .chain_update(&previous)
            .chain_update(passphrase)
            .chain_update(&iv[..8])
            .finalize();
        previous = digest.to_vec();
        key.extend_from_slice(&previous);
    }
    key.truncate(key_len);

    fn open<C: KeyIvInit + BlockModeDecrypt>(key: &[u8], iv: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        let mut buffer = data.to_vec();
        let length = C::new_from_slices(key, iv)
            .ok()?
            .decrypt_padded::<Pkcs7>(&mut buffer)
            .ok()?
            .len();
        buffer.truncate(length);
        Some(buffer)
    }
    let plain = match cipher.as_str() {
        "AES-128-CBC" => open::<cbc::Decryptor<aes::Aes128>>(&key, &iv, data),
        "AES-192-CBC" => open::<cbc::Decryptor<aes::Aes192>>(&key, &iv, data),
        "AES-256-CBC" => open::<cbc::Decryptor<aes::Aes256>>(&key, &iv, data),
        _ => open::<cbc::Decryptor<des::TdesEde3>>(&key, &iv, data),
    };
    plain.ok_or_else(|| CoreError::new("私钥解密失败（私钥口令不对）"))
}

fn decode_hex(text: &str) -> Option<Vec<u8>> {
    if !text.len().is_multiple_of(2) || !text.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).ok())
        .collect()
}
