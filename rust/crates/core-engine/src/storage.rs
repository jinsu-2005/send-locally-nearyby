use std::path::Path;
use std::sync::Mutex;

use anyhow::{Context, Result};
use rusqlite::{params, Connection, OptionalExtension};

use core_protocol::types::{DeviceOs, FileCategory, HistoryItem, HistoryKind, TransferDirection, TransferStatus};

use crate::config::EngineConfig;

pub struct StateStore {
    conn: Mutex<Connection>,
}

#[derive(Debug, Clone)]
pub struct PartialTransferRecord {
    pub resume_key: String,
    pub part_path: String,
    pub target_path: String,
    pub expected_size: u64,
    pub bytes_written: u64,
}

impl StateStore {
    pub fn open(data_dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(data_dir).context("create state data_dir")?;
        let db_path = data_dir.join("localshare.db");
        let conn = Connection::open(db_path).context("open sqlite database")?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;

        conn.execute_batch(
            "
            CREATE TABLE IF NOT EXISTS kv_settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS trusted_peers (
                device_id TEXT PRIMARY KEY,
                alias TEXT NOT NULL,
                cert_fingerprint TEXT NOT NULL,
                first_seen_ms INTEGER NOT NULL,
                last_seen_ms INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS history (
                id TEXT PRIMARY KEY,
                session_id TEXT NOT NULL,
                peer_alias TEXT NOT NULL,
                peer_os TEXT NOT NULL,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                saved_path TEXT,
                text_content TEXT,
                size_bytes INTEGER NOT NULL,
                direction TEXT NOT NULL,
                status TEXT NOT NULL,
                category TEXT NOT NULL,
                blake3_hex TEXT,
                created_at_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_history_created ON history(created_at_ms DESC);

            CREATE TABLE IF NOT EXISTS partial_transfers (
                resume_key TEXT PRIMARY KEY,
                part_path TEXT NOT NULL,
                target_path TEXT NOT NULL,
                expected_size INTEGER NOT NULL,
                bytes_written INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            ",
        )?;

        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    pub fn load_config(&self) -> Result<Option<EngineConfig>> {
        let conn = self.conn.lock().unwrap();
        let val: Option<String> = conn
            .query_row(
                "SELECT value FROM kv_settings WHERE key = 'engine_config'",
                [],
                |row| row.get(0),
            )
            .optional()?;
        match val {
            Some(json) => Ok(Some(serde_json::from_str(&json)?)),
            None => Ok(None),
        }
    }

    pub fn save_config(&self, cfg: &EngineConfig) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        let json = serde_json::to_string(cfg)?;
        conn.execute(
            "INSERT INTO kv_settings(key, value) VALUES('engine_config', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![json],
        )?;
        Ok(())
    }

    pub fn upsert_trusted_peer(&self, device_id: &str, alias: &str, fingerprint: &str) -> Result<bool> {
        let now = chrono::Utc::now().timestamp_millis();
        let conn = self.conn.lock().unwrap();
        let existing: Option<String> = conn
            .query_row(
                "SELECT cert_fingerprint FROM trusted_peers WHERE device_id = ?1",
                params![device_id],
                |r| r.get(0),
            )
            .optional()?;

        if let Some(prev_fp) = existing {
            if prev_fp != fingerprint {
                return Ok(false); // Key mismatch! Caller should warn user before trusting.
            }
            conn.execute(
                "UPDATE trusted_peers SET alias = ?2, last_seen_ms = ?3 WHERE device_id = ?1",
                params![device_id, alias, now],
            )?;
            return Ok(true);
        }

        conn.execute(
            "INSERT INTO trusted_peers(device_id, alias, cert_fingerprint, first_seen_ms, last_seen_ms)
             VALUES(?1, ?2, ?3, ?4, ?4)",
            params![device_id, alias, fingerprint, now],
        )?;
        Ok(true)
    }

    pub fn get_trusted_fingerprint(&self, device_id: &str) -> Result<Option<String>> {
        let conn = self.conn.lock().unwrap();
        let fp = conn
            .query_row(
                "SELECT cert_fingerprint FROM trusted_peers WHERE device_id = ?1",
                params![device_id],
                |r| r.get(0),
            )
            .optional()?;
        Ok(fp)
    }

    pub fn insert_history(&self, item: &HistoryItem) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR REPLACE INTO history
             (id, session_id, peer_alias, peer_os, kind, title, saved_path, text_content, size_bytes, direction, status, category, blake3_hex, created_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
            params![
                item.id,
                item.session_id,
                item.peer_alias,
                serde_json::to_string(&item.peer_os)?,
                serde_json::to_string(&item.kind)?,
                item.title,
                item.saved_path,
                item.text_content,
                item.size_bytes as i64,
                serde_json::to_string(&item.direction)?,
                serde_json::to_string(&item.status)?,
                serde_json::to_string(&item.category)?,
                item.blake3_hex,
                item.created_at_ms,
            ],
        )?;
        Ok(())
    }

    pub fn list_history(&self, limit: u32, filter_kind: Option<HistoryKind>, query: Option<&str>) -> Result<Vec<HistoryItem>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, session_id, peer_alias, peer_os, kind, title, saved_path, text_content, size_bytes, direction, status, category, blake3_hex, created_at_ms
             FROM history ORDER BY created_at_ms DESC LIMIT ?1",
        )?;

        let rows = stmt.query_map(params![limit.max(1) as i64], |r| {
            let peer_os_s: String = r.get(3)?;
            let kind_s: String = r.get(4)?;
            let dir_s: String = r.get(9)?;
            let status_s: String = r.get(10)?;
            let cat_s: String = r.get(11)?;

            Ok(HistoryItem {
                id: r.get(0)?,
                session_id: r.get(1)?,
                peer_alias: r.get(2)?,
                peer_os: serde_json::from_str(&peer_os_s).unwrap_or(DeviceOs::Unknown),
                kind: serde_json::from_str(&kind_s).unwrap_or(HistoryKind::File),
                title: r.get(5)?,
                saved_path: r.get(6)?,
                text_content: r.get(7)?,
                size_bytes: r.get::<_, i64>(8)?.max(0) as u64,
                direction: serde_json::from_str(&dir_s).unwrap_or(TransferDirection::Incoming),
                status: serde_json::from_str(&status_s).unwrap_or(TransferStatus::Completed),
                category: serde_json::from_str(&cat_s).unwrap_or(FileCategory::Other),
                blake3_hex: r.get(12)?,
                created_at_ms: r.get(13)?,
            })
        })?;

        let q = query.map(|s| s.trim().to_ascii_lowercase()).filter(|s| !s.is_empty());
        let mut items = Vec::new();
        for row in rows {
            let item = row?;
            if let Some(fk) = filter_kind {
                if fk == HistoryKind::File && item.kind == HistoryKind::Text {
                    continue;
                }
                if fk == HistoryKind::Text && item.kind != HistoryKind::Text {
                    continue;
                }
            }
            if let Some(ref needle) = q {
                let hay = format!(
                    "{} {} {}",
                    item.title.to_ascii_lowercase(),
                    item.peer_alias.to_ascii_lowercase(),
                    item.text_content.as_deref().unwrap_or("").to_ascii_lowercase()
                );
                if !hay.contains(needle) {
                    continue;
                }
            }
            items.push(item);
        }
        Ok(items)
    }

    pub fn delete_history_item(&self, id: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute("DELETE FROM history WHERE id = ?1", params![id])?;
        Ok(())
    }

    pub fn clear_history(&self) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute("DELETE FROM history", [])?;
        Ok(())
    }

    pub fn upsert_partial(&self, rec: &PartialTransferRecord) -> Result<()> {
        let now = chrono::Utc::now().timestamp_millis();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO partial_transfers(resume_key, part_path, target_path, expected_size, bytes_written, updated_at_ms)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(resume_key) DO UPDATE SET
               part_path = excluded.part_path,
               target_path = excluded.target_path,
               expected_size = excluded.expected_size,
               bytes_written = excluded.bytes_written,
               updated_at_ms = excluded.updated_at_ms",
            params![
                rec.resume_key,
                rec.part_path,
                rec.target_path,
                rec.expected_size as i64,
                rec.bytes_written as i64,
                now
            ],
        )?;
        Ok(())
    }

    pub fn get_partial(&self, resume_key: &str) -> Result<Option<PartialTransferRecord>> {
        let conn = self.conn.lock().unwrap();
        let rec = conn
            .query_row(
                "SELECT resume_key, part_path, target_path, expected_size, bytes_written FROM partial_transfers WHERE resume_key = ?1",
                params![resume_key],
                |r| {
                    Ok(PartialTransferRecord {
                        resume_key: r.get(0)?,
                        part_path: r.get(1)?,
                        target_path: r.get(2)?,
                        expected_size: r.get::<_, i64>(3)?.max(0) as u64,
                        bytes_written: r.get::<_, i64>(4)?.max(0) as u64,
                    })
                },
            )
            .optional()?;
        Ok(rec)
    }

    pub fn remove_partial(&self, resume_key: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "DELETE FROM partial_transfers WHERE resume_key = ?1",
            params![resume_key],
        )?;
        Ok(())
    }
}
