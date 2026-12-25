//! SSH 连接、认证、终端会话和一次性命令。

use std::{
    borrow::Cow,
    io,
    net::SocketAddr,
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};

use russh::{
    ChannelMsg, ChannelReadHalf, ChannelWriteHalf, Disconnect, MethodKind, Pty,
    client::{self, AuthResult, Handle, Msg},
    kex,
    keys::{Algorithm, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate},
};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    net::TcpStream,
    sync::{Mutex, mpsc, oneshot},
    task::JoinSet,
    time::{Instant, sleep, timeout},
};

use crate::{CancelToken, CoreError, Result, keys};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const LOGIN_TIMEOUT: Duration = Duration::from_secs(20);
/// 多个地址（IPv6/IPv4）错开起跑的间隔，RFC 8305 建议 250 毫秒。
const ADDRESS_STAGGER: Duration = Duration::from_millis(250);
const MAX_STDOUT: usize = 1 << 20;
const MAX_STDERR: usize = 1 << 18;

#[derive(uniffi::Record)]
pub struct SshLogin {
    pub address: String,
    pub port: u16,
    pub username: String,
    /// true：先用私钥，密码兜底；false：只用密码。
    pub use_key: bool,
    pub private_key: String,
    pub key_passphrase: String,
    pub password: String,
    /// 已信任的主机公钥 blob（base64），可为空。只用来让服务器优先出示同类型的公钥，
    /// 免得它换一把别的类型的钥匙被误报成“指纹变化”；是否信任仍由 HostKeyVerifier 决定。
    pub known_host_key: String,
}

/// 认证前调用：返回 false 就断开，此时密码和私钥都还没有发出去。
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait HostKeyVerifier: Send + Sync {
    async fn verify(&self, fingerprint: String, host_key: String) -> bool;
}

// MARK: 认证方式

enum Credential {
    Key(Arc<russh::keys::PrivateKey>),
    /// RSA 私钥配指定的签名算法；None 是老服务器才收的 ssh-rsa (SHA-1)。
    Rsa(Arc<russh::keys::PrivateKey>, Option<HashAlg>),
    Password(String),
}

struct Attempt {
    label: String,
    credential: Credential,
}

fn attempts(login: &SshLogin) -> Result<Vec<Attempt>> {
    let mut attempts = Vec::new();
    if login.use_key && !login.private_key.is_empty() {
        let key = Arc::new(keys::parse_private_key(&login.private_key, &login.key_passphrase)?);
        match key.algorithm() {
            Algorithm::Rsa { .. } => {
                for (hash, name) in [
                    (Some(HashAlg::Sha256), "rsa-sha2-256"),
                    (Some(HashAlg::Sha512), "rsa-sha2-512"),
                    (None, "ssh-rsa，老服务器"),
                ] {
                    attempts.push(Attempt {
                        label: format!("RSA 私钥（{name}）"),
                        credential: Credential::Rsa(key.clone(), hash),
                    });
                }
            }
            Algorithm::Ed25519 => attempts.push(Attempt {
                label: "Ed25519 私钥".into(),
                credential: Credential::Key(key),
            }),
            Algorithm::Ecdsa { curve } => attempts.push(Attempt {
                label: format!("ECDSA {} 私钥", curve.as_str().replace("nistp", "P-")),
                credential: Credential::Key(key),
            }),
            other => return Err(CoreError::new(format!("不支持的私钥类型（{other}）"))),
        }
    }
    if !login.password.is_empty() {
        attempts.push(Attempt {
            label: "密码".into(),
            credential: Credential::Password(login.password.clone()),
        });
    }
    if attempts.is_empty() {
        return Err(CoreError::new("缺少凭据，请编辑服务器补全密码或私钥"));
    }
    Ok(attempts)
}

// MARK: 握手

struct Client {
    verifier: Arc<dyn HostKeyVerifier>,
    state: Arc<HandshakeState>,
}

#[derive(Default)]
struct HandshakeState {
    /// 正在等用户看指纹，这段时间不算超时。
    asking_user: AtomicBool,
    rejected: AtomicBool,
}

impl client::Handler for Client {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        key: &PublicKeyOrCertificate,
    ) -> std::result::Result<bool, russh::Error> {
        let trusted = match keys::host_key_identity(key) {
            Some((fingerprint, blob)) => {
                self.state.asking_user.store(true, Ordering::Relaxed);
                let trusted = self.verifier.verify(fingerprint, blob).await;
                self.state.asking_user.store(false, Ordering::Relaxed);
                trusted
            }
            None => false,
        };
        self.state.rejected.store(!trusted, Ordering::Relaxed);
        Ok(trusted)
    }
}

fn client_config(known_host_key: &str) -> client::Config {
    let mut preferred = russh::Preferred::DEFAULT;
    // russh 默认不带 NIST 曲线的密钥交换，部分加固过的服务器只开了它们。
    let position = preferred
        .kex
        .iter()
        .position(|name| *name == kex::DH_GEX_SHA256)
        .unwrap_or(preferred.kex.len());
    preferred.kex.to_mut().splice(
        position..position,
        [kex::ECDH_SHA2_NISTP256, kex::ECDH_SHA2_NISTP384, kex::ECDH_SHA2_NISTP521],
    );
    if let Ok(known) = russh::keys::parse_public_key_base64(known_host_key) {
        let same_type = |algorithm: &Algorithm| match known.algorithm() {
            Algorithm::Rsa { .. } => matches!(algorithm, Algorithm::Rsa { .. }),
            known => *algorithm == known,
        };
        preferred.key.to_mut().sort_by_key(|algorithm| !same_type(algorithm));
    }
    let mut config = client::Config::default();
    config.client_id = russh::SshId::Standard(Cow::Borrowed("SSH-2.0-LinTerm"));
    config.preferred = preferred;
    config
}

async fn resolve(address: &str, port: u16) -> Result<Vec<SocketAddr>> {
    let host = address.to_owned();
    // tokio 和标准库遇到 IPv4 字面量会跳过 getaddrinfo，在只有 IPv6 的蜂窝网络（NAT64）
    // 上就连不出去；交给系统解析，iOS 会合成可用的 IPv6 地址。
    let lookup = tokio::task::spawn_blocking(move || {
        let hints = dns_lookup::AddrInfoHints {
            socktype: dns_lookup::SockType::Stream.into(),
            ..Default::default()
        };
        dns_lookup::getaddrinfo(Some(&host), Some(&port.to_string()), Some(hints)).map(|found| {
            found.filter_map(|info| Some(info.ok()?.sockaddr)).collect::<Vec<_>>()
        })
    });
    match timeout(CONNECT_TIMEOUT, lookup).await {
        Ok(Ok(Ok(found))) if !found.is_empty() => Ok(found),
        _ => Err(CoreError::new("找不到服务器，请检查地址和网络")),
    }
}

async fn open_socket(address: &str, port: u16) -> Result<TcpStream> {
    let candidates = resolve(address, port).await?;
    let mut racing = JoinSet::new();
    for (index, candidate) in candidates.into_iter().enumerate() {
        racing.spawn(async move {
            sleep(ADDRESS_STAGGER * index as u32).await;
            TcpStream::connect(candidate).await
        });
    }
    let first_connected = async {
        let mut last_error = None;
        while let Some(result) = racing.join_next().await {
            match result {
                Ok(Ok(socket)) => return Ok(socket),
                Ok(Err(error)) => last_error = Some(error),
                Err(_) => {}
            }
        }
        Err(last_error)
    };
    match timeout(CONNECT_TIMEOUT, first_connected).await {
        Ok(Ok(socket)) => {
            // 失败只影响按键延迟，不影响连接。
            let _ = socket.set_nodelay(true);
            Ok(socket)
        }
        Ok(Err(error)) => {
            let detail = error.map(|e| format!("［{e}］")).unwrap_or_default();
            Err(CoreError::new(format!("连不上服务器，请检查地址、端口、防火墙和网络{detail}")))
        }
        Err(_) => Err(CoreError::new("超时：服务器没有响应，请检查地址、端口、防火墙和网络")),
    }
}

/// russh 的会话跑在独立任务里，握手没完成就放弃时它会一直占着套接字等服务器。
/// 这里在握手的 future 被丢弃（HandshakeGuard 随之释放）时让读取报错，会话随即退出。
struct GuardedSocket {
    socket: TcpStream,
    guard: Option<oneshot::Receiver<()>>,
}

struct HandshakeGuard(oneshot::Sender<()>);

impl GuardedSocket {
    fn new(socket: TcpStream) -> (Self, HandshakeGuard) {
        let (sender, receiver) = oneshot::channel();
        (Self { socket, guard: Some(receiver) }, HandshakeGuard(sender))
    }
}

impl HandshakeGuard {
    fn finished(self) {
        // 会话已经退出时没有接收方，无需处理。
        let _ = self.0.send(());
    }
}

impl AsyncRead for GuardedSocket {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        if let Some(guard) = &mut self.guard {
            match Pin::new(guard).poll(cx) {
                Poll::Ready(Ok(())) => self.guard = None,
                Poll::Ready(Err(_)) => {
                    return Poll::Ready(Err(io::ErrorKind::ConnectionAborted.into()));
                }
                Poll::Pending => {}
            }
        }
        Pin::new(&mut self.socket).poll_read(cx, buf)
    }
}

impl AsyncWrite for GuardedSocket {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.socket).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.socket).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.socket).poll_shutdown(cx)
    }
}

async fn handshake(login: &SshLogin, verifier: &Arc<dyn HostKeyVerifier>) -> Result<Handle<Client>> {
    let socket = open_socket(&login.address, login.port).await?;
    let (socket, guard) = GuardedSocket::new(socket);
    let state = Arc::new(HandshakeState::default());
    let client = Client { verifier: verifier.clone(), state: state.clone() };
    let config = Arc::new(client_config(&login.known_host_key));
    let connecting = client::connect_stream(config, socket, client);
    tokio::pin!(connecting);
    let mut deadline = Instant::now() + CONNECT_TIMEOUT;
    let result = loop {
        tokio::select! {
            result = &mut connecting => break result,
            () = tokio::time::sleep_until(deadline) => {
                if !state.asking_user.load(Ordering::Relaxed) {
                    return Err(CoreError::new("超时：服务器没有及时完成 SSH 握手"));
                }
                deadline = Instant::now() + CONNECT_TIMEOUT;
            }
        }
    };
    guard.finished();
    result.map_err(|error| {
        if state.rejected.load(Ordering::Relaxed) {
            CoreError::HostKeyRejected
        } else {
            describe(&error)
        }
    })
}

fn describe(error: &russh::Error) -> CoreError {
    use russh::Error as E;
    let explanation = match error {
        E::NoCommonAlgo { .. } => "加密算法协商失败，服务器和琳终端没有共同支持的算法",
        E::Version => "对方不是 SSH 服务，请检查端口",
        E::WrongServerSig => "服务器的主机密钥签名无效，已断开",
        E::HUP | E::Disconnect | E::IO(_) | E::SendError | E::RecvError => "网络中断或服务器断开了连接",
        E::ConnectionTimeout | E::KeepaliveTimeout | E::InactivityTimeout | E::Elapsed(_) => {
            "超时：服务器没有及时响应"
        }
        E::ChannelOpenFailure(_) => "登录后无法打开会话通道",
        _ => "SSH 协议错误",
    };
    // 原文可能带服务器发来的内容，而说明会写进终端，去掉控制字符。
    let raw: String = error
        .to_string()
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .take(400)
        .collect();
    CoreError::new(format!("{explanation}［{raw}］"))
}

// MARK: 登录

enum Outcome {
    LoggedIn,
    Refused { reason: String, connection_lost: bool },
}

async fn authenticate(
    handle: &mut Handle<Client>,
    username: &str,
    credential: &Credential,
) -> Result<Outcome> {
    let (result, method) = match credential {
        Credential::Password(password) => {
            (handle.authenticate_password(username, password).await, MethodKind::Password)
        }
        Credential::Key(key) => {
            let key = PrivateKeyWithHashAlg::new(key.clone(), None);
            (handle.authenticate_publickey(username, key).await, MethodKind::PublicKey)
        }
        Credential::Rsa(key, hash) => {
            let key = PrivateKeyWithHashAlg::new(key.clone(), *hash);
            (handle.authenticate_publickey(username, key).await, MethodKind::PublicKey)
        }
    };
    // russh 在连接断开时也报“认证失败”，要靠 is_closed 区分。
    let refused = |reason: &str| Outcome::Refused {
        reason: reason.into(),
        connection_lost: handle.is_closed(),
    };
    Ok(match result.map_err(|error| describe(&error))? {
        AuthResult::Success => Outcome::LoggedIn,
        AuthResult::Failure { .. } if handle.is_closed() => refused("服务器断开了连接"),
        AuthResult::Failure { partial_success: true, .. } => {
            refused("服务器还要求第二种验证方式，琳终端暂不支持")
        }
        AuthResult::Failure { remaining_methods, .. } if !remaining_methods.contains(&method) => {
            refused(if method == MethodKind::Password {
                "服务器不允许密码登录"
            } else {
                "服务器不接受这把私钥，或不允许私钥登录"
            })
        }
        AuthResult::Failure { .. } if method == MethodKind::Password => {
            refused("服务器拒绝了登录（用户名或密码不对，或该用户被禁止登录）")
        }
        AuthResult::Failure { .. } => {
            refused("服务器拒绝了这把私钥（用户名不对，或公钥没加到服务器）")
        }
    })
}

async fn login(login: &SshLogin, verifier: Arc<dyn HostKeyVerifier>) -> Result<Handle<Client>> {
    let attempts = attempts(login)?;
    let mut failures = Vec::new();
    let mut handle = handshake(login, &verifier).await?;
    // 在同一条连接上试过几次；服务器可能限制每条连接的次数。
    let mut tried_here = 0;
    let mut supported_rsa = None;
    for attempt in &attempts {
        if let Credential::Rsa(_, hash) = &attempt.credential {
            if supported_rsa.is_none() {
                supported_rsa = Some(handle.best_supported_rsa_hash().await.ok().flatten());
            }
            // 服务器说了支持哪种签名就只试那一种；没说才逐个试。
            if let Some(Some(best)) = supported_rsa
                && best != *hash
            {
                continue;
            }
        }
        loop {
            let outcome = timeout(
                LOGIN_TIMEOUT,
                authenticate(&mut handle, &login.username, &attempt.credential),
            )
            .await
            .unwrap_or_else(|_| Err(CoreError::new("超时：服务器没有回应登录请求")));
            match outcome {
                Ok(Outcome::LoggedIn) => return Ok(handle),
                Ok(Outcome::Refused { connection_lost: true, .. }) if tried_here > 0 => {
                    // 是前几次失败用光了这条连接的次数，不是这种方式不行，换条连接重试。
                    handle = handshake(login, &verifier).await?;
                    tried_here = 0;
                    continue;
                }
                Ok(Outcome::Refused { reason, connection_lost }) => {
                    failures.push(format!("{}：{reason}", attempt.label));
                    tried_here += 1;
                    if connection_lost && !std::ptr::eq(attempt, &attempts[attempts.len() - 1]) {
                        handle = handshake(login, &verifier).await?;
                        tried_here = 0;
                    }
                }
                Err(CoreError::Failed { message }) => {
                    failures.push(format!("{}：{message}", attempt.label));
                    return Err(CoreError::new(failures.join("\n")));
                }
                Err(error) => return Err(error),
            }
            break;
        }
    }
    Err(CoreError::new(failures.join("\n")))
}

/// 连接并登录。失败说明按尝试顺序一行一条。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ssh_connect(
    request: SshLogin,
    verifier: Arc<dyn HostKeyVerifier>,
    cancel: Arc<CancelToken>,
) -> Result<Arc<SshConnection>> {
    let handle = cancel.guard(login(&request, verifier)).await?;
    Ok(Arc::new(SshConnection { handle }))
}

// MARK: 已登录的连接

#[derive(uniffi::Object)]
pub struct SshConnection {
    handle: Handle<Client>,
}

#[uniffi::export(async_runtime = "tokio")]
impl SshConnection {
    /// 打开带 PTY 的登录 shell。
    pub async fn open_shell(&self, cols: u32, rows: u32) -> Result<Arc<SshShell>> {
        let channel = self.handle.channel_open_session().await.map_err(|e| describe(&e))?;
        channel
            .request_pty(true, "xterm-256color", cols, rows, 0, 0, &[(Pty::ECHO, 1)])
            .await
            .map_err(|e| describe(&e))?;
        channel.request_shell(true).await.map_err(|e| describe(&e))?;
        let (reader, writer) = channel.split();
        let (input, commands) = mpsc::unbounded_channel();
        tokio::spawn(write_loop(writer, commands));
        Ok(Arc::new(SshShell {
            reader: Mutex::new(ShellReader { channel: reader, exit: None, requests_pending: 2 }),
            input,
        }))
    }

    /// 执行一条命令并收集输出（stdout 最多 1 MB）；stdout 为空时返回 stderr。
    pub async fn exec(
        &self,
        command: String,
        timeout_secs: u32,
        cancel: Arc<CancelToken>,
    ) -> Result<String> {
        let run = async {
            let mut channel =
                self.handle.channel_open_session().await.map_err(|e| describe(&e))?;
            channel.exec(true, command).await.map_err(|e| describe(&e))?;
            let mut stdout = Vec::new();
            let mut stderr = Vec::new();
            let mut finished = false;
            while let Some(message) = channel.wait().await {
                match message {
                    ChannelMsg::Data { data } => append(&mut stdout, &data, MAX_STDOUT),
                    ChannelMsg::ExtendedData { data, .. } => append(&mut stderr, &data, MAX_STDERR),
                    ChannelMsg::Failure => return Err(CoreError::new("服务器不允许执行命令")),
                    ChannelMsg::Eof | ChannelMsg::ExitStatus { .. } | ChannelMsg::Close => {
                        finished = true;
                    }
                    _ => {}
                }
            }
            if !finished {
                return Err(CoreError::new("命令还没跑完，连接就断了"));
            }
            let stdout = String::from_utf8_lossy(&stdout);
            let stderr = String::from_utf8_lossy(&stderr);
            Ok(if stdout.trim().is_empty() { stderr.trim().to_owned() } else { stdout.into_owned() })
        };
        let limited = async {
            timeout(Duration::from_secs(timeout_secs.into()), run)
                .await
                .unwrap_or_else(|_| Err(CoreError::new("远端命令超时")))
        };
        cancel.guard(limited).await
    }

    pub async fn close(&self) {
        // 对端已经断开时会失败，结果一样。
        let _ = self.handle.disconnect(Disconnect::ByApplication, "", "").await;
    }
}

fn append(buffer: &mut Vec<u8>, data: &[u8], limit: usize) {
    let room = limit.saturating_sub(buffer.len());
    buffer.extend_from_slice(&data[..data.len().min(room)]);
}

// MARK: 终端会话

enum ShellInput {
    Data(Vec<u8>),
    Resize { cols: u32, rows: u32 },
}

async fn write_loop(
    channel: ChannelWriteHalf<Msg>,
    mut commands: mpsc::UnboundedReceiver<ShellInput>,
) {
    while let Some(command) = commands.recv().await {
        let sent = match command {
            ShellInput::Data(data) => channel.data_bytes(data).await,
            ShellInput::Resize { cols, rows } => channel.window_change(cols, rows, 0, 0).await,
        };
        if sent.is_err() {
            return;
        }
    }
    // SshShell 已释放。
    let _ = channel.close().await;
}

struct ShellReader {
    channel: ChannelReadHalf,
    exit: Option<ShellExit>,
    /// 还没收到答复的 PTY、shell 请求数。
    requests_pending: u8,
}

enum ShellExit {
    Status(u32),
    Signal(String),
}

#[derive(uniffi::Object)]
pub struct SshShell {
    reader: Mutex<ShellReader>,
    input: mpsc::UnboundedSender<ShellInput>,
}

#[uniffi::export(async_runtime = "tokio")]
impl SshShell {
    /// 等下一段输出。shell 正常退出返回 None，异常退出或断线抛错。
    /// 不取就不会继续收，流量由服务器端窗口自然压住。
    pub async fn next_output(&self) -> Result<Option<Vec<u8>>> {
        let mut reader = self.reader.lock().await;
        loop {
            match reader.channel.wait().await {
                Some(ChannelMsg::Data { data } | ChannelMsg::ExtendedData { data, .. }) => {
                    return Ok(Some(data.to_vec()));
                }
                Some(ChannelMsg::ExitStatus { exit_status }) => {
                    reader.exit = Some(ShellExit::Status(exit_status));
                }
                Some(ChannelMsg::ExitSignal { signal_name, .. }) => {
                    reader.exit = Some(ShellExit::Signal(format!("{signal_name:?}")));
                }
                Some(ChannelMsg::Success) => {
                    reader.requests_pending = reader.requests_pending.saturating_sub(1);
                }
                Some(ChannelMsg::Failure) if reader.requests_pending > 0 => {
                    return Err(CoreError::new("服务器不允许打开终端"));
                }
                Some(ChannelMsg::Close) | None => {
                    return match reader.exit.take() {
                        Some(ShellExit::Status(0)) => Ok(None),
                        Some(ShellExit::Status(code)) => {
                            Err(CoreError::new(format!("远端 shell 已退出（退出码 {code}）")))
                        }
                        Some(ShellExit::Signal(name)) => {
                            Err(CoreError::new(format!("远端 shell 被信号终止（{name}）")))
                        }
                        None => Err(CoreError::new("网络中断或服务器断开了连接")),
                    };
                }
                Some(_) => {}
            }
        }
    }

    /// 排队发送，不阻塞；多次调用保持先后顺序。
    pub fn write(&self, data: Vec<u8>) {
        // 会话结束后没有接收方，丢弃即可。
        let _ = self.input.send(ShellInput::Data(data));
    }

    pub fn resize(&self, cols: u32, rows: u32) {
        let _ = self.input.send(ShellInput::Resize { cols, rows });
    }
}
