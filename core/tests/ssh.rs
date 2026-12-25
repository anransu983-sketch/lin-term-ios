//! 对着本机真实的 OpenSSH sshd 测；密钥由 ssh-keygen 现场生成。

use std::{
    net::TcpListener,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

use linterm_core::*;
use tempfile::TempDir;

const PASSPHRASE: &str = "key pass 口令";

struct Sshd {
    dir: TempDir,
    port: u16,
    child: Child,
}

impl Drop for Sshd {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn run(program: &str, args: &[&str]) {
    let output = Command::new(program).args(args).output().unwrap();
    assert!(output.status.success(), "{program} {args:?}: {output:?}");
}

fn keygen(path: &Path, args: &[&str]) {
    let path = path.to_str().unwrap();
    run("ssh-keygen", &[&["-q", "-f", path], args].concat());
}

impl Sshd {
    fn start(config: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        for kind in ["ed25519", "ecdsa", "rsa"] {
            keygen(&dir.path().join(format!("host_{kind}")), &["-t", kind, "-N", ""]);
        }
        let path = dir.path().display();
        // sshd 对同一选项只认第一次出现的值，所以调用方的配置放最前面。
        let text = format!(
            "{config}\nPort {port}\nListenAddress 127.0.0.1\nHostKey {path}/host_ed25519\n\
             HostKey {path}/host_ecdsa\nHostKey {path}/host_rsa\nPidFile none\nStrictModes no\n\
             AuthorizedKeysFile {path}/authorized_keys\nPasswordAuthentication no\n\
             PermitRootLogin yes\nUsePAM no\n"
        );
        std::fs::write(dir.path().join("sshd_config"), text).unwrap();
        let child = Command::new("/usr/sbin/sshd")
            .args(["-D", "-e", "-f"])
            .arg(dir.path().join("sshd_config"))
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let sshd = Self { dir, port, child };
        for _ in 0..100 {
            if std::net::TcpStream::connect(("127.0.0.1", port)).is_ok() {
                return sshd;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("sshd did not start");
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.path(name)).unwrap()
    }

    /// 生成一把已授权的登录密钥，返回私钥文本。
    fn authorized_key(&self, args: &[&str]) -> String {
        let path = self.path("login");
        let _ = std::fs::remove_file(&path);
        keygen(&path, args);
        std::fs::copy(self.path("login.pub"), self.path("authorized_keys")).unwrap();
        self.read("login")
    }

    fn login(&self, private_key: String) -> SshLogin {
        SshLogin {
            address: "127.0.0.1".into(),
            port: self.port,
            username: std::env::var("USER").unwrap_or_else(|_| "root".into()),
            use_key: true,
            private_key,
            key_passphrase: PASSPHRASE.into(),
            password: String::new(),
            known_host_key: String::new(),
        }
    }
}

struct Trust {
    answer: bool,
    asked: AtomicUsize,
    seen: Mutex<Option<(String, String)>>,
}

impl Trust {
    fn new(answer: bool) -> Arc<Self> {
        Arc::new(Self { answer, asked: AtomicUsize::new(0), seen: Mutex::new(None) })
    }
}

#[async_trait::async_trait]
impl HostKeyVerifier for Trust {
    async fn verify(&self, fingerprint: String, host_key: String) -> bool {
        self.asked.fetch_add(1, Ordering::Relaxed);
        *self.seen.lock().unwrap() = Some((fingerprint, host_key));
        self.answer
    }
}

async fn connect(login: SshLogin) -> Result<Arc<SshConnection>, CoreError> {
    ssh_connect(login, Trust::new(true), Arc::new(CancelToken::new())).await
}

async fn exec(connection: &SshConnection, command: &str, secs: u32) -> Result<String, CoreError> {
    connection.exec(command.into(), secs, Arc::new(CancelToken::new())).await
}

async fn check_login(login: SshLogin, what: &str) {
    let connection = connect(login).await.unwrap_or_else(|e| panic!("{what}: {e}"));
    let output = exec(&connection, "echo logged-in", 10).await.unwrap();
    assert_eq!(output, "logged-in\n", "{what}");
    connection.close().await;
}

#[tokio::test]
async fn logs_in_with_every_key_type_and_format() {
    let sshd = Sshd::start("");
    let kinds: &[&[&str]] = &[
        &["-t", "ed25519"],
        &["-t", "ecdsa", "-b", "256"],
        &["-t", "ecdsa", "-b", "384"],
        &["-t", "ecdsa", "-b", "521"],
        &["-t", "rsa", "-b", "2048"],
        &["-t", "rsa", "-b", "4096"],
    ];
    for kind in kinds {
        // Ed25519 没有 PEM 写法，ssh-keygen 会照样写成 OpenSSH 格式。
        for format in ["RFC4716", "PEM", "PKCS8"] {
            for passphrase in ["", PASSPHRASE] {
                let key = sshd.authorized_key(&[kind, &["-m", format, "-N", passphrase][..]].concat());
                let what = format!("{kind:?} {format} encrypted={}", !passphrase.is_empty());
                let line = public_key_line(&key, PASSPHRASE).unwrap();
                let public = sshd.read("login.pub");
                let expected: Vec<_> = public.split(' ').take(2).collect();
                assert_eq!(line.split(' ').take(2).collect::<Vec<_>>(), expected, "{what}");
                check_login(sshd.login(key), &what).await;
            }
        }
    }
}

#[tokio::test]
async fn logs_in_with_openssl_pem_variants() {
    let sshd = Sshd::start("");
    sshd.authorized_key(&["-t", "rsa", "-b", "2048", "-m", "PEM", "-N", ""]);
    let plain = sshd.path("login");
    let encrypted = sshd.path("encrypted");
    for cipher in ["-aes128", "-aes192", "-aes256", "-des3"] {
        run("openssl", &[
            "rsa", "-traditional", cipher, "-passout", &format!("pass:{PASSPHRASE}"),
            "-in", plain.to_str().unwrap(), "-out", encrypted.to_str().unwrap(),
        ]);
        let key = sshd.read("encrypted");
        assert!(key.contains("DEK-Info"));
        // 粘贴时常见的 CRLF 和缩进
        let pasted = key.replace('\n', "\r\n  ");
        check_login(sshd.login(pasted), cipher).await;
        assert!(public_key_line(&key, "wrong").is_err());
        let error = public_key_line(&key, "").unwrap_err().to_string();
        assert!(error.contains("填写私钥口令"), "{error}");
    }
}

#[tokio::test]
async fn generated_key_works() {
    let sshd = Sshd::start("");
    let pair = generate_ed25519().unwrap();
    std::fs::write(sshd.path("authorized_keys"), &pair.public_key).unwrap();
    check_login(sshd.login(pair.private_key), "generated").await;
}

#[tokio::test]
async fn rsa_uses_the_only_signature_the_server_accepts() {
    for algorithm in ["rsa-sha2-256", "rsa-sha2-512", "ssh-rsa"] {
        let sshd = Sshd::start(&format!("PubkeyAcceptedAlgorithms {algorithm}\nMaxAuthTries 1"));
        let key = sshd.authorized_key(&["-t", "rsa", "-b", "3072", "-N", ""]);
        check_login(sshd.login(key), algorithm).await;
    }
}

#[tokio::test]
async fn reconnects_when_the_server_limits_attempts() {
    // 第一把（未授权的）钥匙用光次数后，密码仍应在新连接上得到明确答复。
    let sshd = Sshd::start("MaxAuthTries 1");
    sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
    let mut login = sshd.login(generate_ed25519().unwrap().private_key);
    login.password = "wrong".into();
    let error = connect(login).await.err().unwrap().to_string();
    let lines: Vec<_> = error.lines().collect();
    assert_eq!(lines.len(), 2, "{error}");
    assert!(lines[0].starts_with("Ed25519 私钥："), "{error}");
    assert!(lines[1].starts_with("密码："), "{error}");
}

#[tokio::test]
async fn host_key_matches_ssh_keygen_and_keeps_known_type() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
    // 安卓端可能记的是 RSA/ECDSA 主机公钥：服务器得继续出示同一把，不能误报指纹变化。
    for kind in ["ed25519", "ecdsa", "rsa"] {
        let public = sshd.read(&format!("host_{kind}.pub"));
        let blob = public.split(' ').nth(1).unwrap().to_owned();
        let trust = Trust::new(true);
        let mut login = sshd.login(key.clone());
        login.known_host_key = blob.clone();
        ssh_connect(login, trust.clone(), Arc::new(CancelToken::new())).await.unwrap();
        let (fingerprint, seen) = trust.seen.lock().unwrap().clone().unwrap();
        assert_eq!(seen, blob, "{kind}");
        let listed = Command::new("ssh-keygen")
            .arg("-lf")
            .arg(sshd.path(&format!("host_{kind}.pub")))
            .output()
            .unwrap();
        assert!(String::from_utf8(listed.stdout).unwrap().contains(&fingerprint));
    }
}

#[tokio::test]
async fn rejected_host_key_stops_before_login() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "rsa", "-N", ""]);
    let trust = Trust::new(false);
    let result = ssh_connect(sshd.login(key), trust.clone(), Arc::new(CancelToken::new())).await;
    assert_eq!(result.err(), Some(CoreError::HostKeyRejected));
    assert_eq!(trust.asked.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn negotiates_with_restricted_servers() {
    for config in [
        "KexAlgorithms ecdh-sha2-nistp256",
        "KexAlgorithms ecdh-sha2-nistp384",
        "KexAlgorithms ecdh-sha2-nistp521",
        "KexAlgorithms diffie-hellman-group14-sha256",
        "Ciphers aes256-gcm@openssh.com",
        "Ciphers aes128-ctr\nMACs hmac-sha2-256",
        "HostKeyAlgorithms rsa-sha2-256",
    ] {
        let sshd = Sshd::start(config);
        let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
        check_login(sshd.login(key), config).await;
    }
}

async fn read_until(shell: &SshShell, needle: &str) -> String {
    let mut seen = Vec::new();
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let chunk = shell.next_output().await.unwrap().expect("shell ended early");
            seen.extend(chunk);
            if String::from_utf8_lossy(&seen).contains(needle) {
                return String::from_utf8_lossy(&seen).into_owned();
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("never saw {needle}"))
}

#[tokio::test]
async fn shell_streams_resizes_and_exits() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
    let connection = connect(sshd.login(key)).await.unwrap();
    let shell = connection.open_shell(80, 24).await.unwrap();
    shell.write(b"stty size; echo T=$TERM\r".to_vec());
    let output = read_until(&shell, "T=xterm-256color").await;
    assert!(output.contains("24 80"), "{output}");
    shell.resize(132, 50);
    shell.write(b"stty size\r".to_vec());
    read_until(&shell, "50 132").await;
    // 逐字节连发必须保持顺序
    for byte in b"echo 0123456789abcdefghijklmnopqrstuvwxyz | tr a-z A-Z\r" {
        shell.write(vec![*byte]);
    }
    read_until(&shell, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ").await;
    // 超过一个窗口（2 MB）的输出
    shell.write(b"head -c 6000000 /dev/zero | tr '\\0' x; echo; echo big-$((1+1))-done\r".to_vec());
    assert!(read_until(&shell, "big-2-done").await.len() > 6_000_000);
    shell.write(b"exit 7\r".to_vec());
    let error = loop {
        match shell.next_output().await {
            Ok(Some(_)) => {}
            Ok(None) => panic!("exit status lost"),
            Err(error) => break error.to_string(),
        }
    };
    assert!(error.contains("退出码 7"), "{error}");
}

#[tokio::test]
async fn exec_reports_stderr_timeout_and_nonzero_exit() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
    let connection = connect(sshd.login(key)).await.unwrap();
    assert_eq!(exec(&connection, "echo oops >&2; exit 3", 10).await.unwrap(), "oops");
    assert_eq!(exec(&connection, "echo out; exit 3", 10).await.unwrap(), "out\n");
    let error = exec(&connection, "sleep 30", 1).await.unwrap_err();
    assert_eq!(error.to_string(), "远端命令超时");
}

fn sshd_children(sshd: &Sshd) -> usize {
    let output = Command::new("pgrep").args(["-P", &sshd.child.id().to_string()]).output().unwrap();
    String::from_utf8(output.stdout).unwrap().lines().count()
}

async fn wait_for_no_children(sshd: &Sshd, what: &str) {
    for _ in 0..100 {
        if sshd_children(sshd) == 0 {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("{what}: connection leaked");
}

struct SlowToAnswer;
#[async_trait::async_trait]
impl HostKeyVerifier for SlowToAnswer {
    async fn verify(&self, _: String, _: String) -> bool {
        tokio::time::sleep(Duration::from_secs(12)).await;
        true
    }
}

#[tokio::test]
async fn dropping_or_cancelling_releases_the_connection() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);

    let connection = connect(sshd.login(key.clone())).await.unwrap();
    let shell = connection.open_shell(80, 24).await.unwrap();
    connection.close().await;
    drop((shell, connection));
    wait_for_no_children(&sshd, "close").await;

    let connection = connect(sshd.login(key.clone())).await.unwrap();
    drop(connection);
    wait_for_no_children(&sshd, "drop").await;

    let cancel = Arc::new(CancelToken::new());
    let pending = tokio::spawn(ssh_connect(sshd.login(key), Trust::new(true), cancel.clone()));
    cancel.cancel();
    assert_eq!(pending.await.unwrap().err(), Some(CoreError::Cancelled));
    wait_for_no_children(&sshd, "cancel").await;
}

#[tokio::test]
async fn cancelling_a_stalled_handshake_closes_the_socket() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let login = SshLogin {
        address: "127.0.0.1".into(),
        port: listener.local_addr().unwrap().port(),
        username: "root".into(),
        use_key: false,
        private_key: String::new(),
        key_passphrase: String::new(),
        password: "x".into(),
        known_host_key: String::new(),
    };
    let cancel = Arc::new(CancelToken::new());
    let pending = tokio::spawn(ssh_connect(login, Trust::new(true), cancel.clone()));
    let (mut socket, _) = listener.accept().await.unwrap();
    socket.write_all(b"SSH-2.0-Stalled\r\n").await.unwrap();
    let mut buffer = [0; 4096];
    // 等到客户端发出 KEXINIT，再也不回话。
    while socket.read(&mut buffer).await.unwrap() < 200 {}
    cancel.cancel();
    assert_eq!(pending.await.unwrap().err(), Some(CoreError::Cancelled));
    let closed = async { while matches!(socket.read(&mut buffer).await, Ok(n) if n > 0) {} };
    tokio::time::timeout(Duration::from_secs(3), closed).await.expect("socket leaked");
}

#[tokio::test]
async fn time_spent_confirming_the_fingerprint_is_not_a_timeout() {
    let sshd = Sshd::start("");
    let key = sshd.authorized_key(&["-t", "ed25519", "-N", ""]);
    let cancel = Arc::new(CancelToken::new());
    ssh_connect(sshd.login(key), Arc::new(SlowToAnswer), cancel).await.unwrap();
}

#[tokio::test]
async fn connection_errors_are_readable_and_hide_the_address() {
    let sshd = Sshd::start("");
    let mut login = sshd.login(generate_ed25519().unwrap().private_key);
    login.port = 1;
    let error = connect(login).await.err().unwrap().to_string();
    assert!(error.contains("连不上服务器") && !error.contains("127.0.0.1"), "{error}");
    let mut login = sshd.login(generate_ed25519().unwrap().private_key);
    login.address = "no-such-host.invalid".into();
    let error = connect(login).await.err().unwrap().to_string();
    assert!(error.contains("找不到服务器") && !error.contains("no-such-host"), "{error}");
}
