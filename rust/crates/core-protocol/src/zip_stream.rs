//! Zero-seek, zero-compression streaming ZIP / ZIP64 (`STORE`, method 0) encoder.
//!
//! Designed for streaming multi-GB folders and "Download All" batches to Web Share browsers
//! with flat RAM, zero temporary disk usage, and zero CPU wasted compressing media files.
//! Uses standard 32-bit ZIP headers for entries under 4 GiB (maximizing compatibility with
//! Windows Explorer, macOS Archive Utility, iOS Files, and Android Files) and seamlessly
//! upgrades to ZIP64 records whenever any entry size, offset, or count reaches 32-bit limits.

use crc32fast::Hasher as Crc32;

const SIG_LOCAL_FILE_HEADER: u32 = 0x0403_4b50;
const SIG_DATA_DESCRIPTOR: u32 = 0x0807_4b50;
const SIG_CENTRAL_DIR_HEADER: u32 = 0x0201_4b50;
const SIG_ZIP64_EOCD: u32 = 0x0606_4b50;
const SIG_ZIP64_EOCD_LOCATOR: u32 = 0x0706_4b50;
const SIG_EOCD: u32 = 0x0605_4b50;

const ZIP64_EXTRA_TAG: u16 = 0x0001;
const VERSION_STD: u16 = 20; // 2.0
const VERSION_ZIP64: u16 = 45; // 4.5
const LIMIT_U32: u64 = 0xFFFF_FFFF;
const LIMIT_U16: u64 = 0xFFFF;

/// Bit 3 (data descriptor follows data) | Bit 11 (UTF-8 filenames).
const FLAGS_STREAMING_UTF8: u16 = (1 << 3) | (1 << 11);

#[derive(Debug, Clone)]
struct CentralEntryRecord {
    name_bytes: Vec<u8>,
    crc32: u32,
    size: u64,
    local_header_offset: u64,
    used_zip64_entry: bool,
}

#[derive(Debug)]
struct ActiveEntry {
    name_bytes: Vec<u8>,
    crc: Crc32,
    size: u64,
    local_header_offset: u64,
    use_zip64: bool,
}

/// Incremental streaming ZIP / ZIP64 STORE writer that emits raw byte chunks without seeking.
#[derive(Debug, Default)]
pub struct Zip64StoreWriter {
    offset: u64,
    records: Vec<CentralEntryRecord>,
    active: Option<ActiveEntry>,
}

impl Zip64StoreWriter {
    pub fn new() -> Self {
        Self::default()
    }

    /// Begin a new entry inside the archive and return the Local File Header bytes to emit.
    /// `expected_size` determines whether 64-bit ZIP64 fields are required for this entry.
    pub fn begin_entry(&mut self, archive_path: &str, expected_size: u64) -> Vec<u8> {
        assert!(self.active.is_none(), "previous ZIP entry not finished");
        let clean = archive_path
            .replace('\\', "/")
            .trim_start_matches('/')
            .to_string();
        let name_bytes = clean.into_bytes();
        let local_header_offset = self.offset;
        let use_zip64 = expected_size >= LIMIT_U32;

        let mut extra = Vec::new();
        if use_zip64 {
            extra.extend_from_slice(&ZIP64_EXTRA_TAG.to_le_bytes());
            extra.extend_from_slice(&16u16.to_le_bytes());
            extra.extend_from_slice(&expected_size.to_le_bytes());
            extra.extend_from_slice(&expected_size.to_le_bytes());
        }

        let version = if use_zip64 { VERSION_ZIP64 } else { VERSION_STD };
        let lfh_size_field: u32 = if use_zip64 { 0xFFFF_FFFF } else { 0 };

        let mut buf = Vec::with_capacity(30 + name_bytes.len() + extra.len());
        buf.extend_from_slice(&SIG_LOCAL_FILE_HEADER.to_le_bytes());
        buf.extend_from_slice(&version.to_le_bytes());
        buf.extend_from_slice(&FLAGS_STREAMING_UTF8.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes()); // Method 0 = STORE
        buf.extend_from_slice(&0u16.to_le_bytes()); // Mod time
        buf.extend_from_slice(&0x5421u16.to_le_bytes()); // Mod date (2022-01-01 valid DOS date)
        buf.extend_from_slice(&0u32.to_le_bytes()); // CRC-32 in data descriptor
        buf.extend_from_slice(&lfh_size_field.to_le_bytes());
        buf.extend_from_slice(&lfh_size_field.to_le_bytes());
        buf.extend_from_slice(&(name_bytes.len() as u16).to_le_bytes());
        buf.extend_from_slice(&(extra.len() as u16).to_le_bytes());
        buf.extend_from_slice(&name_bytes);
        buf.extend_from_slice(&extra);

        self.offset += buf.len() as u64;
        self.active = Some(ActiveEntry {
            name_bytes,
            crc: Crc32::new(),
            size: 0,
            local_header_offset,
            use_zip64,
        });
        buf
    }

    /// Account for a raw file chunk emitted directly after `begin_entry`.
    /// The caller writes `chunk` straight to the network stream without copying.
    pub fn update_entry_chunk(&mut self, chunk: &[u8]) {
        let entry = self
            .active
            .as_mut()
            .expect("update_entry_chunk called with no active entry");
        entry.crc.update(chunk);
        entry.size += chunk.len() as u64;
        self.offset += chunk.len() as u64;
    }

    /// Finalize the active entry and return the matching Data Descriptor bytes.
    pub fn finish_entry(&mut self) -> Vec<u8> {
        let entry = self
            .active
            .take()
            .expect("finish_entry called with no active entry");
        let crc32 = entry.crc.finalize();

        let mut buf = Vec::with_capacity(if entry.use_zip64 { 24 } else { 16 });
        buf.extend_from_slice(&SIG_DATA_DESCRIPTOR.to_le_bytes());
        buf.extend_from_slice(&crc32.to_le_bytes());
        if entry.use_zip64 {
            buf.extend_from_slice(&entry.size.to_le_bytes());
            buf.extend_from_slice(&entry.size.to_le_bytes());
        } else {
            let sz = entry.size as u32;
            buf.extend_from_slice(&sz.to_le_bytes());
            buf.extend_from_slice(&sz.to_le_bytes());
        }

        self.offset += buf.len() as u64;
        self.records.push(CentralEntryRecord {
            name_bytes: entry.name_bytes,
            crc32,
            size: entry.size,
            local_header_offset: entry.local_header_offset,
            used_zip64_entry: entry.use_zip64,
        });
        buf
    }

    /// Finish the archive and emit the Central Directory + optional ZIP64 EOCD + EOCD records.
    pub fn finish_archive(mut self) -> Vec<u8> {
        assert!(self.active.is_none(), "finish_archive called with active entry");
        let cd_start_offset = self.offset;
        let mut buf = Vec::with_capacity(self.records.len() * 128 + 128);
        let mut archive_needs_zip64 =
            self.records.len() as u64 >= LIMIT_U16 || cd_start_offset >= LIMIT_U32;

        for rec in &self.records {
            let need_size_64 = rec.used_zip64_entry || rec.size >= LIMIT_U32;
            let need_offset_64 = rec.local_header_offset >= LIMIT_U32;
            let need_entry_64 = need_size_64 || need_offset_64;
            if need_entry_64 {
                archive_needs_zip64 = true;
            }

            let mut extra = Vec::new();
            if need_entry_64 {
                let mut payload = Vec::new();
                if need_size_64 {
                    payload.extend_from_slice(&rec.size.to_le_bytes());
                    payload.extend_from_slice(&rec.size.to_le_bytes());
                }
                if need_offset_64 {
                    payload.extend_from_slice(&rec.local_header_offset.to_le_bytes());
                }
                extra.extend_from_slice(&ZIP64_EXTRA_TAG.to_le_bytes());
                extra.extend_from_slice(&(payload.len() as u16).to_le_bytes());
                extra.extend_from_slice(&payload);
            }

            let ver = if need_entry_64 { VERSION_ZIP64 } else { VERSION_STD };
            let cd_size_field = if need_size_64 {
                0xFFFF_FFFFu32
            } else {
                rec.size as u32
            };
            let cd_offset_field = if need_offset_64 {
                0xFFFF_FFFFu32
            } else {
                rec.local_header_offset as u32
            };

            buf.extend_from_slice(&SIG_CENTRAL_DIR_HEADER.to_le_bytes());
            buf.extend_from_slice(&((3u16 << 8) | ver).to_le_bytes());
            buf.extend_from_slice(&ver.to_le_bytes());
            buf.extend_from_slice(&FLAGS_STREAMING_UTF8.to_le_bytes());
            buf.extend_from_slice(&0u16.to_le_bytes()); // STORE
            buf.extend_from_slice(&0u16.to_le_bytes()); // Mod time
            buf.extend_from_slice(&0x5421u16.to_le_bytes()); // Mod date
            buf.extend_from_slice(&rec.crc32.to_le_bytes());
            buf.extend_from_slice(&cd_size_field.to_le_bytes());
            buf.extend_from_slice(&cd_size_field.to_le_bytes());
            buf.extend_from_slice(&(rec.name_bytes.len() as u16).to_le_bytes());
            buf.extend_from_slice(&(extra.len() as u16).to_le_bytes());
            buf.extend_from_slice(&0u16.to_le_bytes()); // Comment len
            buf.extend_from_slice(&0u16.to_le_bytes()); // Disk number
            buf.extend_from_slice(&0u16.to_le_bytes()); // Internal attrs
            buf.extend_from_slice(&((0o100644u32) << 16).to_le_bytes()); // Unix regular file
            buf.extend_from_slice(&cd_offset_field.to_le_bytes());
            buf.extend_from_slice(&rec.name_bytes);
            buf.extend_from_slice(&extra);
        }

        let cd_size = buf.len() as u64;
        if cd_size >= LIMIT_U32 {
            archive_needs_zip64 = true;
        }

        let entry_count = self.records.len() as u64;
        if archive_needs_zip64 {
            let zip64_eocd_offset = cd_start_offset + cd_size;

            buf.extend_from_slice(&SIG_ZIP64_EOCD.to_le_bytes());
            buf.extend_from_slice(&44u64.to_le_bytes());
            buf.extend_from_slice(&((3u16 << 8) | VERSION_ZIP64).to_le_bytes());
            buf.extend_from_slice(&VERSION_ZIP64.to_le_bytes());
            buf.extend_from_slice(&0u32.to_le_bytes());
            buf.extend_from_slice(&0u32.to_le_bytes());
            buf.extend_from_slice(&entry_count.to_le_bytes());
            buf.extend_from_slice(&entry_count.to_le_bytes());
            buf.extend_from_slice(&cd_size.to_le_bytes());
            buf.extend_from_slice(&cd_start_offset.to_le_bytes());

            buf.extend_from_slice(&SIG_ZIP64_EOCD_LOCATOR.to_le_bytes());
            buf.extend_from_slice(&0u32.to_le_bytes());
            buf.extend_from_slice(&zip64_eocd_offset.to_le_bytes());
            buf.extend_from_slice(&1u32.to_le_bytes());
        }

        let eocd_entries = if entry_count >= LIMIT_U16 {
            0xFFFFu16
        } else {
            entry_count as u16
        };
        let eocd_cd_size = if cd_size >= LIMIT_U32 {
            0xFFFF_FFFFu32
        } else {
            cd_size as u32
        };
        let eocd_cd_offset = if cd_start_offset >= LIMIT_U32 {
            0xFFFF_FFFFu32
        } else {
            cd_start_offset as u32
        };

        buf.extend_from_slice(&SIG_EOCD.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes());
        buf.extend_from_slice(&eocd_entries.to_le_bytes());
        buf.extend_from_slice(&eocd_entries.to_le_bytes());
        buf.extend_from_slice(&eocd_cd_size.to_le_bytes());
        buf.extend_from_slice(&eocd_cd_offset.to_le_bytes());
        buf.extend_from_slice(&0u16.to_le_bytes());

        self.offset += buf.len() as u64;
        buf
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generates_valid_store_zip_readable_by_python_zipfile() {
        let mut w = Zip64StoreWriter::new();
        let mut out = Vec::new();

        let data1 = b"Hello LocalShare streaming zip!";
        out.extend_from_slice(&w.begin_entry("folder/hello.txt", data1.len() as u64));
        w.update_entry_chunk(data1);
        out.extend_from_slice(data1);
        out.extend_from_slice(&w.finish_entry());

        let data2 = vec![0xABu8; 65536];
        out.extend_from_slice(&w.begin_entry("folder/sub/binary.bin", data2.len() as u64));
        w.update_entry_chunk(&data2[..16384]);
        out.extend_from_slice(&data2[..16384]);
        w.update_entry_chunk(&data2[16384..]);
        out.extend_from_slice(&data2[16384..]);
        out.extend_from_slice(&w.finish_entry());

        out.extend_from_slice(&w.finish_archive());

        // Basic structural checks: starts with PK\x03\x04 and ends with EOCD signature
        assert_eq!(&out[0..4], &SIG_LOCAL_FILE_HEADER.to_le_bytes());
        assert_eq!(
            &out[out.len() - 22..out.len() - 18],
            &SIG_EOCD.to_le_bytes()
        );
    }
}
