use z2ow_tg_transparent::limits::{auto_max_connections, runtime_memory_budget, soft_nofile_limit};

const MIB: usize = 1024 * 1024;

#[test]
fn default_connection_limit_reserves_listener_and_runtime_descriptors() {
    assert_eq!(auto_max_connections(1024, usize::MAX, 1, 0, 512), 495);
    assert_eq!(auto_max_connections(1024, usize::MAX, 1, 8, 512), 491);
}

#[test]
fn connection_limit_grows_with_the_fd_limit() {
    assert!(
        auto_max_connections(65_536, usize::MAX, 1, 8, 512)
            > auto_max_connections(1024, usize::MAX, 1, 8, 512)
    );
}

#[test]
fn unlimited_fd_budget_has_a_sane_connection_cap() {
    assert_eq!(
        auto_max_connections(usize::MAX, usize::MAX, 1, 8, 1024),
        512
    );
}

#[test]
fn tiny_fd_budget_can_prevent_startup() {
    assert_eq!(auto_max_connections(64, usize::MAX, 1, 8, 512), 11);
    assert_eq!(auto_max_connections(0, usize::MAX, 1, 8, 512), 0);
}

#[test]
fn connection_limit_respects_router_memory_and_configured_cap() {
    assert_eq!(runtime_memory_budget(64 * MIB, 40 * MIB), 24 * MIB);
    assert_eq!(auto_max_connections(1024, 2 * MIB, MIB / 2, 8, 32), 4);
    assert_eq!(auto_max_connections(1024, 32 * MIB, MIB / 2, 8, 16), 16);
}

#[test]
fn soft_nofile_limit_reports_a_usable_budget() {
    let limit = soft_nofile_limit();

    assert!(limit > 0);
    assert!(auto_max_connections(limit, 32 * MIB, MIB / 2, 8, 32) <= 32);
}
