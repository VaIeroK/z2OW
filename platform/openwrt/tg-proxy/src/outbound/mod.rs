//! Прямой исходящий TCP connector с поддержкой SO_MARK на Linux.

mod connector;
mod network;

#[cfg(target_os = "linux")]
pub(crate) use network::NetworkEvents;

pub use connector::{OutboundConnector, OutboundError};

/// Метка сокетов Telegram для обхода повторного REDIRECT в `tg.sh`.
/// Пакеты сохраняют доступ к общей обработке NFQUEUE через z2ow.
pub(crate) const BYPASS_MARK: u32 = 0x1000_0000;
