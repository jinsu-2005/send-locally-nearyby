use std::path::{Path, PathBuf};

/// Windows reserved device filenames (case-insensitive, with or without extension).
const WINDOWS_RESERVED: &[&str] = &[
    "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8",
    "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
];

const MAX_COMPONENT_BYTES: usize = 200;

/// Sanitize a single filename or directory component across Windows, macOS, Linux, Android, and iOS.
pub fn sanitize_component(raw: &str) -> String {
    let mut cleaned = String::with_capacity(raw.len());
    for ch in raw.chars() {
        let is_illegal = matches!(
            ch,
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' | '\0'..='\x1f' | '\x7f'
        );
        if is_illegal {
            cleaned.push('_');
        } else {
            cleaned.push(ch);
        }
    }

    // Trim leading/trailing spaces and trailing dots (Windows strips trailing dots/spaces).
    let trimmed = cleaned.trim().trim_end_matches(['.', ' ']);
    let mut candidate = if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        "untitled".to_string()
    } else {
        trimmed.to_string()
    };

    // Guard against Windows reserved device names (e.g. CON, NUL.txt, com1.pdf).
    let stem = candidate
        .split('.')
        .next()
        .unwrap_or("")
        .to_ascii_uppercase();
    if WINDOWS_RESERVED.contains(&stem.as_str()) {
        candidate = format!("_{candidate}");
    }

    // Enforce safe component byte length while keeping extension intact.
    if candidate.len() > MAX_COMPONENT_BYTES {
        candidate = truncate_preserving_ext(&candidate, MAX_COMPONENT_BYTES);
    }

    candidate
}

fn truncate_preserving_ext(name: &str, max_bytes: usize) -> String {
    if name.len() <= max_bytes {
        return name.to_string();
    }
    let path = Path::new(name);
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| e.len() <= 20);
    let suffix = match ext {
        Some(e) => format!(".{e}"),
        None => String::new(),
    };
    let stem_budget = max_bytes.saturating_sub(suffix.len()).max(1);
    let stem_src = match ext {
        Some(e) => &name[..name.len() - e.len() - 1],
        None => name,
    };
    let mut end = stem_budget.min(stem_src.len());
    while end > 0 && !stem_src.is_char_boundary(end) {
        end -= 1;
    }
    let truncated_stem = stem_src[..end].trim_end_matches(['.', ' ']);
    let final_stem = if truncated_stem.is_empty() {
        "file"
    } else {
        truncated_stem
    };
    format!("{final_stem}{suffix}")
}

/// Sanitize a relative folder path (e.g. `"Trip/Day 1/../photo.jpg"` -> `PathBuf("Trip/Day 1/photo.jpg")`).
/// Strips drive prefixes, root slashes, and `..` / `.` traversal segments.
pub fn sanitize_relative_path(raw: &str) -> PathBuf {
    let normalized = raw.replace('\\', "/");
    let mut out = PathBuf::new();

    for segment in normalized.split('/') {
        let s = segment.trim();
        if s.is_empty() || s == "." || s == ".." {
            continue;
        }
        // Drop Windows drive letter segments like "C:"
        if s.len() == 2 && s.as_bytes()[1] == b':' && s.as_bytes()[0].is_ascii_alphabetic() {
            continue;
        }
        out.push(sanitize_component(s));
    }

    if out.as_os_str().is_empty() {
        out.push("untitled");
    }
    out
}

/// Resolve duplicate filename collisions cleanly: `photo.jpg` -> `photo (1).jpg`, `photo (2).jpg`.
pub fn unique_path(desired: &Path) -> PathBuf {
    if !desired.exists() {
        return desired.to_path_buf();
    }

    let parent = desired.parent().unwrap_or_else(|| Path::new(""));
    let file_name = desired
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("file");

    let (stem, ext) = split_stem_ext(file_name);

    for idx in 1..=9999u32 {
        let candidate_name = match ext {
            Some(e) => format!("{stem} ({idx}).{e}"),
            None => format!("{stem} ({idx})"),
        };
        let candidate = parent.join(candidate_name);
        if !candidate.exists() {
            return candidate;
        }
    }

    let fallback = format!("{stem}_{}", uuid::Uuid::new_v4().simple());
    match ext {
        Some(e) => parent.join(format!("{fallback}.{e}")),
        None => parent.join(fallback),
    }
}

fn split_stem_ext(file_name: &str) -> (&str, Option<&str>) {
    if let Some(dot) = file_name.rfind('.') {
        if dot > 0 && dot < file_name.len() - 1 {
            return (&file_name[..dot], Some(&file_name[dot + 1..]));
        }
    }
    (file_name, None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_traversal_and_windows_illegals() {
        let p = sanitize_relative_path("../../C:/evil\\folder:1/bad*name?.txt.");
        assert_eq!(p, PathBuf::from("evil").join("folder_1").join("bad_name_.txt"));
    }

    #[test]
    fn prefixes_windows_reserved_names() {
        assert_eq!(sanitize_component("CON"), "_CON");
        assert_eq!(sanitize_component("nul.txt"), "_nul.txt");
        assert_eq!(sanitize_component("Com9.pdf"), "_Com9.pdf");
        assert_eq!(sanitize_component("normal.png"), "normal.png");
    }

    #[test]
    fn resolves_duplicate_filenames() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("photo.jpg");
        std::fs::write(&p, b"1").unwrap();
        let p1 = unique_path(&p);
        assert_eq!(p1.file_name().unwrap(), "photo (1).jpg");
        std::fs::write(&p1, b"2").unwrap();
        let p2 = unique_path(&p);
        assert_eq!(p2.file_name().unwrap(), "photo (2).jpg");
    }
}
