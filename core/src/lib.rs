//! 琳终端内核：SSH 连接与认证、私钥解析、安卓（梦盒 sshtty）迁移包读写。
//!
//! 界面、钥匙串和“是否信任这台主机”的决定都留在 Swift；这里不落盘，
//! 也不记录任何地址或凭据。

mod backup;
mod keys;
mod ssh;

pub use backup::{BackupServer, ImportProgress, QuickCommand, export_backup, import_backup};
pub use keys::{GeneratedKey, generate_ed25519, public_key_line};
pub use ssh::{HostKeyVerifier, SshConnection, SshLogin, SshShell, ssh_connect};

use tokio::sync::watch;

uniffi::setup_scaffolding!();

/// message 都是可以直接显示给用户的中文说明，且不含服务器地址。
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("{message}")]
    Failed { message: String },
    #[error("主机指纹未被信任，已在认证前断开")]
    HostKeyRejected,
    #[error("已取消")]
    Cancelled,
}

impl CoreError {
    fn new(message: impl Into<String>) -> Self {
        Self::Failed { message: message.into() }
    }
}

type Result<T> = std::result::Result<T, CoreError>;

/// Swift 的任务取消传不进 Rust，所以要能中途停下的操作都另带一个取消标记。
#[derive(uniffi::Object)]
pub struct CancelToken {
    flag: watch::Sender<bool>,
}

#[uniffi::export]
impl CancelToken {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self { flag: watch::Sender::new(false) }
    }

    pub fn cancel(&self) {
        self.flag.send_replace(true);
    }

    pub fn is_cancelled(&self) -> bool {
        *self.flag.borrow()
    }
}

impl Default for CancelToken {
    fn default() -> Self {
        Self::new()
    }
}

impl CancelToken {
    async fn cancelled(&self) {
        // 发送端由 self 持有，等待期间不会关闭。
        let _ = self.flag.subscribe().wait_for(|cancelled| *cancelled).await;
    }

    /// 等 future 完成；先被取消则丢弃它。
    async fn guard<T>(&self, future: impl Future<Output = Result<T>>) -> Result<T> {
        tokio::select! {
            biased;
            () = self.cancelled() => Err(CoreError::Cancelled),
            result = future => result,
        }
    }
}
