import Foundation

/// Embedded SQLite 3 DDL for HiRes Switcher state and switch history.
enum SchemaSQL {
    static let statements: [String] = [
        "pragma foreign_keys = on;",
        """
        create table if not exists audio_devices (
            id text primary key,
            owner_account text not null default 'local',
            device_uid text not null,
            coreaudio_id integer,
            name text not null,
            transport_type text not null default 'unknown'
                check (transport_type in ('usb', 'built_in', 'bluetooth', 'hdmi_displayport', 'aggregate', 'virtual', 'airplay', 'unknown')),
            is_system_default integer not null default 0 check (is_system_default in (0, 1)),
            is_connected integer not null default 1 check (is_connected in (0, 1)),
            max_supported_rate_hz integer not null default 48000 check (max_supported_rate_hz > 0),
            current_sample_rate_hz integer not null default 44100 check (current_sample_rate_hz > 0),
            current_bit_depth integer check (current_bit_depth is null or current_bit_depth in (16, 24, 32)),
            last_seen_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            created_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            updated_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            unique (owner_account, device_uid)
        );
        """,
        "create index if not exists idx_audio_devices_owner_connected on audio_devices (owner_account, is_connected, is_system_default);",
        "create index if not exists idx_audio_devices_name on audio_devices (name);",
        """
        create table if not exists device_supported_formats (
            id text primary key,
            device_id text not null references audio_devices(id) on delete cascade,
            sample_rate_hz integer not null check (sample_rate_hz > 0),
            bit_depth integer not null check (bit_depth in (16, 24, 32)),
            is_mixable integer not null default 1 check (is_mixable in (0, 1)),
            created_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            updated_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            unique (device_id, sample_rate_hz, bit_depth)
        );
        """,
        "create index if not exists idx_device_supported_formats_device_rate on device_supported_formats (device_id, sample_rate_hz, bit_depth);",
        """
        create table if not exists app_preferences (
            id text primary key,
            owner_account text not null default 'local',
            is_active integer not null default 1 check (is_active in (0, 1)),
            menubar_display_mode text not null default 'icon'
                check (menubar_display_mode in ('icon', 'rate', 'rate_and_bit_depth')),
            bit_depth_switching_enabled integer not null default 0 check (bit_depth_switching_enabled in (0, 1)),
            prefer_sample_rate_multiples integer not null default 0 check (prefer_sample_rate_multiples in (0, 1)),
            launch_at_login integer not null default 0 check (launch_at_login in (0, 1)),
            selected_device_id text references audio_devices(id) on delete set null,
            selected_script_path text,
            script_timeout_ms integer not null default 5000 check (script_timeout_ms between 500 and 30000),
            auto_switch_paused integer not null default 0 check (auto_switch_paused in (0, 1)),
            max_sample_rate_hz integer,
            multi_player_detection_enabled integer not null default 1 check (multi_player_detection_enabled in (0, 1)),
            created_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            updated_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
        );
        """,
        "create unique index if not exists idx_app_preferences_single_active on app_preferences (owner_account) where is_active = 1;",
        "create index if not exists idx_app_preferences_selected_device on app_preferences (selected_device_id);",
        """
        create table if not exists detected_tracks (
            id text primary key,
            owner_account text not null default 'local',
            source_app text not null,
            track_fingerprint text not null,
            sample_rate_hz integer not null check (sample_rate_hz = -1 or sample_rate_hz > 0),
            bit_depth integer check (bit_depth is null or bit_depth in (16, 24, 32)),
            detection_method text not null
                check (detection_method in ('distributed_notification', 'local_file_header', 'oslog_event', 'applescript', 'media_remote', 'manual')),
            detected_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            created_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            updated_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
        );
        """,
        "create index if not exists idx_detected_tracks_owner_detected_at on detected_tracks (owner_account, detected_at desc);",
        "create index if not exists idx_detected_tracks_fingerprint on detected_tracks (track_fingerprint);",
        """
        create table if not exists switch_events (
            id text primary key,
            owner_account text not null default 'local',
            track_id text references detected_tracks(id) on delete set null,
            device_id text not null references audio_devices(id) on delete cascade,
            previous_rate_hz integer not null check (previous_rate_hz = -1 or previous_rate_hz > 0),
            requested_rate_hz integer not null check (requested_rate_hz > 0),
            applied_rate_hz integer not null check (applied_rate_hz > 0),
            requested_bit_depth integer check (requested_bit_depth is null or requested_bit_depth in (16, 24, 32)),
            applied_bit_depth integer check (applied_bit_depth is null or applied_bit_depth in (16, 24, 32)),
            resolution_strategy text not null
                check (resolution_strategy in ('exact', 'integer_multiple', 'nearest_higher', 'nearest_available', 'unchanged')),
            status text not null
                check (status in ('applied', 'skipped', 'failed')),
            error_code text,
            script_invoked integer not null default 0 check (script_invoked in (0, 1)),
            script_exit_code integer,
            duration_ms integer not null default 0 check (duration_ms >= 0),
            created_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
            updated_at text not null default (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
        );
        """,
        "create index if not exists idx_switch_events_owner_created on switch_events (owner_account, created_at desc);",
        "create index if not exists idx_switch_events_device_created on switch_events (device_id, created_at desc);",
        "create index if not exists idx_switch_events_track on switch_events (track_id);",
        "create index if not exists idx_switch_events_status on switch_events (status, created_at desc);"
    ]
}
