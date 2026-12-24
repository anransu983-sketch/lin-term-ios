//! tests/data 里的迁移包由 Python cryptography 独立生成，内容全是虚构的。

use std::sync::Arc;

use linterm_core::*;

const PASSPHRASE: &str = "测试口令-not-a-secret";

struct Quiet;
impl ImportProgress for Quiet {
    fn report(&self, _: f64, _: String) {}
}

fn import(data: &[u8], passphrase: &str) -> Result<Vec<BackupServer>, CoreError> {
    import_backup(data.to_vec(), passphrase, Arc::new(Quiet), Arc::new(CancelToken::new()))
}

fn message(result: Result<Vec<BackupServer>, CoreError>) -> String {
    result.unwrap_err().to_string()
}

fn check_android_servers(servers: &[BackupServer]) {
    assert_eq!(servers.len(), 2);
    let first = &servers[0];
    assert_eq!((first.name.as_str(), first.address.as_str()), ("测试机", "192.0.2.10"));
    assert_eq!((first.port, first.bandwidth, first.use_key), (2222, 500, false));
    assert_eq!(first.password, "pw-1");
    // ssh-keygen -lf 对同一公钥给出的指纹
    assert_eq!(first.fingerprint, "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA");
    assert!(first.host_key.starts_with("AAAAC3NzaC1lZDI1NTE5"));
    let second = &servers[1];
    assert_eq!((second.name.as_str(), second.port, second.use_key), ("example.test", 22, true));
    assert_eq!((second.password.as_str(), second.key_passphrase.as_str()), ("fallback", "kp"));
    // MD5 指纹换算不了，当作没有记录
    assert_eq!((second.fingerprint.as_str(), second.host_key.as_str()), ("", ""));
}

#[test]
fn imports_android_backup() {
    let data = include_bytes!("data/sshtty-v1.json");
    check_android_servers(&import(data, PASSPHRASE).unwrap());
    assert!(message(import(data, "wrong passphrase")).contains("口令错误"));
    assert!(message(import(&data[..data.len() - 9], PASSPHRASE)).contains("解密失败"));
}

#[test]
fn imports_headerless_package_by_guessing() {
    let data = include_bytes!("data/headerless-scrypt.txt");
    check_android_servers(&import(data, PASSPHRASE).unwrap());
}

#[test]
fn imports_old_lin_package() {
    let servers = import(include_bytes!("data/linssh1.bin"), PASSPHRASE).unwrap();
    assert_eq!(servers.len(), 1);
    assert_eq!(servers[0].address, "192.0.2.1");
    assert_eq!(servers[0].private_key, "PEM");
    assert_eq!(servers[0].key_passphrase, "kp");
    assert_eq!(servers[0].commands.as_ref().unwrap()[0].command, "uptime");
}

#[test]
fn exported_package_round_trips() {
    let servers = import(include_bytes!("data/sshtty-v1.json"), PASSPHRASE).unwrap();
    let package = export_backup(servers.clone(), PASSPHRASE).unwrap();
    assert_eq!(import(&package, PASSPHRASE).unwrap(), servers);
    assert!(export_backup(servers, "短口令").is_err());
}

#[test]
fn guessing_stops_when_cancelled() {
    let cancel = Arc::new(CancelToken::new());
    cancel.cancel();
    let data = include_bytes!("data/headerless-scrypt.txt").to_vec();
    let result = import_backup(data, PASSPHRASE, Arc::new(Quiet), cancel);
    assert_eq!(result, Err(CoreError::Cancelled));
}
