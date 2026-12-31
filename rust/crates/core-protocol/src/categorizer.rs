use std::path::{Path, PathBuf};

use crate::sanitizer::{sanitize_component, sanitize_relative_path};
use crate::types::FileCategory;

/// Categorize a standalone file by its extension.
pub fn categorize_filename(filename: &str) -> FileCategory {
    let ext = Path::new(filename)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    match ext.as_str() {
        // Images
        "jpg" | "jpeg" | "png" | "webp" | "heic" | "heif" | "gif" | "bmp" | "svg" | "avif"
        | "ico" | "tif" | "tiff" | "raw" | "dng" | "cr2" | "nef" | "arw" => FileCategory::Images,

        // Videos
        "mp4" | "mkv" | "mov" | "webm" | "avi" | "m4v" | "3gp" | "wmv" | "flv" | "ts" | "mts" => {
            FileCategory::Videos
        }

        // Audio
        "mp3" | "flac" | "wav" | "m4a" | "aac" | "ogg" | "opus" | "wma" | "aiff" | "alac"
        | "mid" | "midi" => FileCategory::Audio,

        // Documents
        "pdf" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx" | "odt" | "ods" | "odp"
        | "txt" | "md" | "markdown" | "csv" | "tsv" | "rtf" | "epub" | "mobi" | "json" | "xml"
        | "yaml" | "yml" | "log" | "pages" | "numbers" | "key" => FileCategory::Documents,

        // Archives
        "zip" | "7z" | "tar" | "gz" | "tgz" | "bz2" | "xz" | "rar" | "zst" | "lz4" | "iso" => {
            FileCategory::Archives
        }

        // Apps & Installers
        "apk" | "apks" | "aab" | "xapk" | "exe" | "msi" | "msix" | "dmg" | "pkg" | "deb"
        | "rpm" | "appimage" | "ipa" | "flatpak" | "snap" => FileCategory::Apps,

        _ => FileCategory::Other,
    }
}

/// Resolve the target destination path for an incoming file under `save_root`.
///
/// - If `relative_path` denotes a multi-segment folder transfer (e.g. `"Trip/day1/a.jpg"`),
///   the internal folder tree is ALWAYS kept intact (placed under `Folders/` when `organize_by_type` is true,
///   or directly under `save_root` when false) so folder contents are never scattered.
/// - Standalone files are sorted into `<save_root>/<Category>/<filename>` when `organize_by_type` is true,
///   or `<save_root>/<filename>` when false.
pub fn resolve_target_path(
    save_root: &Path,
    file_name: &str,
    relative_path: Option<&str>,
    organize_by_type: bool,
) -> (PathBuf, FileCategory) {
    if let Some(rel) = relative_path {
        let sanitized_rel = sanitize_relative_path(rel);
        let component_count = sanitized_rel.components().count();
        if component_count >= 2 {
            let dest = if organize_by_type {
                save_root.join(FileCategory::Folders.folder_name()).join(sanitized_rel)
            } else {
                save_root.join(sanitized_rel)
            };
            return (dest, FileCategory::Folders);
        }
    }

    let safe_name = sanitize_component(file_name);
    let category = categorize_filename(&safe_name);
    let dest = if organize_by_type {
        save_root.join(category.folder_name()).join(safe_name)
    } else {
        save_root.join(safe_name)
    };
    (dest, category)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn categorizes_standalone_files() {
        let root = Path::new("/downloads/LocalShare");
        let (img, cat) = resolve_target_path(root, "Sunset.HEIC", None, true);
        assert_eq!(cat, FileCategory::Images);
        assert_eq!(img, root.join("Images").join("Sunset.HEIC"));

        let (apk, cat) = resolve_target_path(root, "app.apk", None, true);
        assert_eq!(cat, FileCategory::Apps);
        assert_eq!(apk, root.join("Apps").join("app.apk"));

        let (flat, cat) = resolve_target_path(root, "notes.pdf", None, false);
        assert_eq!(cat, FileCategory::Documents);
        assert_eq!(flat, root.join("notes.pdf"));
    }

    #[test]
    fn preserves_folder_tree_intact() {
        let root = Path::new("/downloads/LocalShare");
        let (dest, cat) = resolve_target_path(
            root,
            "photo.jpg",
            Some("Vacation2026/Day1/photo.jpg"),
            true,
        );
        assert_eq!(cat, FileCategory::Folders);
        assert_eq!(
            dest,
            root.join("Folders")
                .join("Vacation2026")
                .join("Day1")
                .join("photo.jpg")
        );
    }
}
