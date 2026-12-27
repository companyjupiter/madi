//! The folder scan and rollup without Foundation, for Windows. Limits, hidden
//! files and ordering follow the macOS scan so both platforms list the same rows.
use super::*;
use std::{cmp::Ordering, fs, time::SystemTime};

const MAX_DEPTH: usize = 4;
const MAX_ITEMS: usize = 2000;

pub fn scan(root: &Path) -> Vec<Node> {
    children(root, 0)
}
fn children(directory: &Path, depth: usize) -> Vec<Node> {
    if depth >= MAX_DEPTH {
        return Vec::new();
    }
    let Ok(items) = fs::read_dir(directory) else {
        return Vec::new();
    };
    let mut nodes: Vec<_> = items
        .flatten()
        .filter(|item| !hidden(item))
        .take(MAX_ITEMS)
        .map(|item| {
            let path = item.path();
            // Like NSURLIsDirectoryKey, a link is not a directory to descend into.
            let is_dir = item.file_type().is_ok_and(|kind| kind.is_dir());
            let is_transcript = !is_dir
                && path
                    .extension()
                    .is_some_and(|extension| extension.eq_ignore_ascii_case("md"));
            let stem = path.file_stem().unwrap_or_default().to_string_lossy();
            Node {
                name: item.file_name().to_string_lossy().into_owned(),
                is_dir,
                children: is_dir.then(|| children(&path, depth + 1)),
                is_transcript,
                is_summary: is_transcript && madi_core::workspace::is_summary_stem(&stem),
                modified: modified(&path),
                path,
            }
        })
        .collect();
    nodes.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| compare(&a.name, &b.name))
    });
    nodes
}
fn hidden(item: &fs::DirEntry) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const HIDDEN: u32 = 0x2;
        if item
            .metadata()
            .is_ok_and(|metadata| metadata.file_attributes() & HIDDEN != 0)
        {
            return true;
        }
    }
    item.file_name().to_string_lossy().starts_with('.')
}
fn modified(path: &Path) -> Option<f64> {
    fs::metadata(path).ok()?.modified().ok().map(seconds)
}
fn seconds(time: SystemTime) -> f64 {
    time.duration_since(SystemTime::UNIX_EPOCH)
        .map(|value| value.as_secs_f64())
        .unwrap_or_default()
}
#[cfg(windows)]
fn compare(a: &str, b: &str) -> Ordering {
    // Explorer's own order: "2.md" before "10.md", in the user's language.
    unsafe {
        windows::Win32::UI::Shell::StrCmpLogicalW(
            &windows::core::HSTRING::from(a),
            &windows::core::HSTRING::from(b),
        )
    }
    .cmp(&0)
}
#[cfg(not(windows))]
fn compare(a: &str, b: &str) -> Ordering {
    a.to_lowercase()
        .cmp(&b.to_lowercase())
        .then_with(|| a.cmp(b))
}

/// Where a moment falls in local days since 1970, and which weekday starts a
/// week (Monday is 0).
pub struct Calendar {
    pub local_day: fn(f64) -> i64,
    pub first_weekday: i64,
}
impl Calendar {
    fn week(&self, date: f64) -> i64 {
        // 1970-01-01 was a Thursday.
        ((self.local_day)(date) + 3 - self.first_weekday).div_euclid(7)
    }
    pub fn weeks_ago(&self, date: f64, now: f64) -> i64 {
        self.week(now) - self.week(date)
    }
}
pub fn statistics(nodes: &[Node], now: f64, calendar: &Calendar) -> madi_core::workspace::Stats {
    fn walk(
        nodes: &[Node],
        stats: &mut madi_core::workspace::Stats,
        now: f64,
        calendar: &Calendar,
    ) {
        for node in nodes {
            if let Some(children) = &node.children {
                walk(children, stats, now, calendar);
            } else if node.is_transcript
                && !node.is_summary
                && let Ok(text) = fs::read_to_string(&node.path)
                && let Some(parsed) = madi_core::transcript::archive::parse(&text)
                // Imported text can contain overflowing numeric timecodes.
                && parsed
                    .lines
                    .iter()
                    .all(|line| line.start.is_finite() && line.end.is_finite())
            {
                let date = modified(&node.path).unwrap_or(now);
                stats.add(&parsed.lines, calendar.weeks_ago(date, now));
            }
        }
    }
    let mut stats = Default::default();
    walk(nodes, &mut stats, now, calendar);
    stats
}

#[cfg(windows)]
pub fn native_calendar() -> Calendar {
    use windows::Win32::Globalization::{GetLocaleInfoEx, LOCALE_IFIRSTDAYOFWEEK};
    let mut value = [0u16; 2];
    let read = unsafe { GetLocaleInfoEx(None, LOCALE_IFIRSTDAYOFWEEK, Some(&mut value)) };
    let first = char::from_u32(value[0].into()).and_then(|digit| digit.to_digit(10));
    Calendar {
        local_day,
        first_weekday: if read > 0 {
            first.unwrap_or(6).into()
        } else {
            6
        },
    }
}
#[cfg(windows)]
fn local_day(date: f64) -> i64 {
    use windows::Win32::{
        Foundation::{FILETIME, SYSTEMTIME},
        System::Time::{
            FileTimeToSystemTime, SystemTimeToFileTime, SystemTimeToTzSpecificLocalTime,
        },
    };
    const DAY: i64 = 86_400;
    // Seconds between the Windows (1601) and Unix epochs.
    const EPOCH: i64 = 11_644_473_600;
    let utc = date.floor() as i64;
    // Convert with the offset that applied on that date, so a daylight-saving
    // change does not move a meeting into another day.
    let local = || -> windows::core::Result<i64> {
        let ticks = ((utc + EPOCH) * 10_000_000) as u64;
        let time = FILETIME {
            dwLowDateTime: ticks as u32,
            dwHighDateTime: (ticks >> 32) as u32,
        };
        let (mut system, mut zoned) = (SYSTEMTIME::default(), SYSTEMTIME::default());
        let mut result = FILETIME::default();
        unsafe {
            FileTimeToSystemTime(&time, &mut system)?;
            SystemTimeToTzSpecificLocalTime(None, &system, &mut zoned)?;
            SystemTimeToFileTime(&zoned, &mut result)?;
        }
        let ticks = (u64::from(result.dwHighDateTime) << 32) | u64::from(result.dwLowDateTime);
        Ok((ticks / 10_000_000) as i64 - EPOCH)
    };
    local().unwrap_or(utc).div_euclid(DAY)
}

#[cfg(test)]
mod tests {
    use super::*;
    const UTC_MONDAY: Calendar = Calendar {
        local_day: |date| (date / 86_400.0).floor() as i64,
        first_weekday: 0,
    };
    // 2026-12-28 00:00 UTC, a Monday.
    const MONDAY: f64 = 1_798_416_000.0;

    #[test]
    fn weeks_change_on_the_first_weekday() {
        let sunday = Calendar {
            first_weekday: 6,
            ..UTC_MONDAY
        };
        assert_eq!(UTC_MONDAY.weeks_ago(MONDAY - 1.0, MONDAY), 1);
        assert_eq!(UTC_MONDAY.weeks_ago(MONDAY, MONDAY + 6.9 * 86_400.0), 0);
        assert_eq!(sunday.weeks_ago(MONDAY - 86_400.0, MONDAY), 0);
        assert_eq!(sunday.weeks_ago(MONDAY - 86_401.0, MONDAY), 1);
        assert_eq!(UTC_MONDAY.weeks_ago(MONDAY - 35.0 * 86_400.0, MONDAY), 5);
    }
    #[test]
    fn scan_lists_folders_first_and_skips_hidden_files() {
        let root = tempfile::tempdir().unwrap();
        let body = "- **[00:01] Speaker 1** one two\n- **[00:03] Speaker 2** three\n";
        fs::create_dir(root.path().join("weekly")).unwrap();
        for name in [
            "b.MD",
            "a 요약.md",
            ".hidden.md",
            "note.txt",
            "weekly/inner.md",
        ] {
            fs::write(root.path().join(name), body).unwrap();
        }
        let nodes = scan(root.path());
        let names: Vec<_> = nodes.iter().map(|node| node.name.as_str()).collect();
        assert_eq!(names, ["weekly", "a 요약.md", "b.MD", "note.txt"]);
        assert!(nodes[1].is_summary && nodes[2].is_transcript && !nodes[3].is_transcript);
        assert_eq!(nodes[0].children.as_ref().unwrap()[0].name, "inner.md");
        assert_eq!(recent(&nodes).len(), 3);
        assert!(scan(&root.path().join("missing")).is_empty());

        let now = SystemTime::now();
        let stats = statistics(&nodes, seconds(now), &UTC_MONDAY);
        assert_eq!((stats.meeting_count, stats.total_words), (2, 6));
        assert_eq!(stats.this_week_count, 2);
        assert_eq!(stats.weekly_trend, [0, 0, 0, 0, 0, 2]);
    }
    #[cfg(windows)]
    #[test]
    fn the_windows_calendar_and_explorer_order_are_available() {
        let calendar = native_calendar();
        assert!((0..7).contains(&calendar.first_weekday));
        // No time zone is a full day away from UTC.
        assert!((local_day(MONDAY + 43_200.0) - 20_815).abs() <= 1);
        assert_eq!(compare("회의 2.md", "회의 10.md"), Ordering::Less);
    }
}
