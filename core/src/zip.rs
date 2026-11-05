//! A ZIP archive written by hand, files stored as they are: what the
//! export bundle is (`export.rs`). No compression, so no dependency: the
//! bulk of a bundle is images that would not shrink, and every unzip on
//! every platform reads a stored archive. Names are UTF-8 (flag bit 11);
//! an archive of more than 65 535 files or 4 GiB gets the ZIP64 records.

const LOCAL: u32 = 0x0403_4b50;
const CENTRAL: u32 = 0x0201_4b50;
const END: u32 = 0x0605_4b50;
const END64: u32 = 0x0606_4b50;
const END64_LOCATOR: u32 = 0x0706_4b50;
const UTF8_NAMES: u16 = 0x0800;
const VERSION: u16 = 20;
const VERSION_ZIP64: u16 = 45;

/// CRC-32 (IEEE 802.3), what ZIP checks a file with.
pub fn crc32(bytes: &[u8]) -> u32 {
    const TABLE: [u32; 256] = {
        let mut table = [0u32; 256];
        let mut i = 0;
        while i < 256 {
            let mut c = i as u32;
            let mut k = 0;
            while k < 8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
                k += 1;
            }
            table[i] = c;
            i += 1;
        }
        table
    };
    !bytes.iter().fold(!0u32, |crc, b| TABLE[((crc ^ u32::from(*b)) & 0xff) as usize] ^ (crc >> 8))
}

struct Entry {
    name: String,
    crc: u32,
    size: u64,
    offset: u64,
}

/// An archive being written.
pub struct ZipWriter {
    out: Vec<u8>,
    entries: Vec<Entry>,
    time: u16,
    date: u16,
}

fn u16le(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn u32le(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn u64le(out: &mut Vec<u8>, v: u64) {
    out.extend_from_slice(&v.to_le_bytes());
}

/// A 32-bit field, or its "see the ZIP64 record" value.
fn capped(v: u64) -> u32 {
    u32::try_from(v).ok().filter(|v| *v != u32::MAX).unwrap_or(u32::MAX)
}

fn overflows(v: u64) -> bool {
    v >= u64::from(u32::MAX)
}

impl ZipWriter {
    /// An empty archive whose files are stamped `at_ms` (UTC; the format
    /// has no zone and no year before 1980).
    pub fn new(at_ms: i64) -> ZipWriter {
        let date = crate::civil::Date::of_ms(at_ms);
        let seconds = at_ms.rem_euclid(crate::civil::DAY_MS) / 1000;
        let (time, date) = if date.year < 1980 || date.year > 2107 { (0, (1 << 5) | 1) } else { ((((seconds / 3600) << 11) | ((seconds / 60 % 60) << 5) | ((seconds % 60) / 2)) as u16, (((date.year - 1980) as u16) << 9) | ((date.month as u16) << 5) | date.day as u16) };
        ZipWriter { out: Vec::new(), entries: Vec::new(), time, date }
    }

    /// Adds a file under a path with `/` between its parts.
    pub fn file(&mut self, name: &str, bytes: &[u8]) {
        let (offset, size, crc) = (self.out.len() as u64, bytes.len() as u64, crc32(bytes));
        let zip64 = overflows(size);
        u32le(&mut self.out, LOCAL);
        u16le(&mut self.out, if zip64 { VERSION_ZIP64 } else { VERSION });
        u16le(&mut self.out, UTF8_NAMES);
        u16le(&mut self.out, 0);
        u16le(&mut self.out, self.time);
        u16le(&mut self.out, self.date);
        u32le(&mut self.out, crc);
        u32le(&mut self.out, capped(size));
        u32le(&mut self.out, capped(size));
        u16le(&mut self.out, name.len() as u16);
        u16le(&mut self.out, if zip64 { 20 } else { 0 });
        self.out.extend_from_slice(name.as_bytes());
        if zip64 {
            u16le(&mut self.out, 1);
            u16le(&mut self.out, 16);
            u64le(&mut self.out, size);
            u64le(&mut self.out, size);
        }
        self.out.extend_from_slice(bytes);
        self.entries.push(Entry { name: name.to_owned(), crc, size, offset });
    }

    /// The archive's bytes.
    pub fn finish(mut self) -> Vec<u8> {
        let directory = self.out.len() as u64;
        for e in &self.entries {
            let mut extra = Vec::new();
            if overflows(e.size) {
                u64le(&mut extra, e.size);
                u64le(&mut extra, e.size);
            }
            if overflows(e.offset) {
                u64le(&mut extra, e.offset);
            }
            let zip64 = !extra.is_empty();
            u32le(&mut self.out, CENTRAL);
            u16le(&mut self.out, if zip64 { VERSION_ZIP64 } else { VERSION });
            u16le(&mut self.out, if zip64 { VERSION_ZIP64 } else { VERSION });
            u16le(&mut self.out, UTF8_NAMES);
            u16le(&mut self.out, 0);
            u16le(&mut self.out, self.time);
            u16le(&mut self.out, self.date);
            u32le(&mut self.out, e.crc);
            u32le(&mut self.out, capped(e.size));
            u32le(&mut self.out, capped(e.size));
            u16le(&mut self.out, e.name.len() as u16);
            u16le(&mut self.out, if zip64 { extra.len() as u16 + 4 } else { 0 });
            u16le(&mut self.out, 0);
            u16le(&mut self.out, 0);
            u16le(&mut self.out, 0);
            u32le(&mut self.out, 0);
            u32le(&mut self.out, capped(e.offset));
            self.out.extend_from_slice(e.name.as_bytes());
            if zip64 {
                u16le(&mut self.out, 1);
                u16le(&mut self.out, extra.len() as u16);
                self.out.extend_from_slice(&extra);
            }
        }
        let end = self.out.len() as u64;
        let (count, size) = (self.entries.len() as u64, end - directory);
        if count > 0xFFFF - 1 || overflows(size) || overflows(directory) {
            u32le(&mut self.out, END64);
            u64le(&mut self.out, 44);
            u16le(&mut self.out, VERSION_ZIP64);
            u16le(&mut self.out, VERSION_ZIP64);
            u32le(&mut self.out, 0);
            u32le(&mut self.out, 0);
            u64le(&mut self.out, count);
            u64le(&mut self.out, count);
            u64le(&mut self.out, size);
            u64le(&mut self.out, directory);
            u32le(&mut self.out, END64_LOCATOR);
            u32le(&mut self.out, 0);
            u64le(&mut self.out, end);
            u32le(&mut self.out, 1);
        }
        let count16 = u16::try_from(count).ok().filter(|c| *c != u16::MAX).unwrap_or(u16::MAX);
        u32le(&mut self.out, END);
        u16le(&mut self.out, 0);
        u16le(&mut self.out, 0);
        u16le(&mut self.out, count16);
        u16le(&mut self.out, count16);
        u32le(&mut self.out, capped(size));
        u32le(&mut self.out, capped(directory));
        u16le(&mut self.out, 0);
        self.out
    }
}

/// Reads a stored archive back: its files by name, each checked against
/// its CRC. For the tests of what writes one; none for bytes that are not
/// an archive this module would write.
pub fn read_stored(zip: &[u8]) -> Option<Vec<(String, Vec<u8>)>> {
    let u16at = |at: usize| Some(u16::from_le_bytes(zip.get(at..at + 2)?.try_into().ok()?));
    let u32at = |at: usize| Some(u32::from_le_bytes(zip.get(at..at + 4)?.try_into().ok()?));
    let u64at = |at: usize| Some(u64::from_le_bytes(zip.get(at..at + 8)?.try_into().ok()?));
    let end = zip.len().checked_sub(22)?;
    if u32at(end)? != END {
        return None;
    }
    let (mut count, mut at) = (u64::from(u16at(end + 10)?), u64::from(u32at(end + 16)?));
    if count == 0xFFFF || at == u64::from(u32::MAX) {
        let locator = end.checked_sub(20)?;
        if u32at(locator)? != END64_LOCATOR {
            return None;
        }
        let end64 = u64at(locator + 8)? as usize;
        if u32at(end64)? != END64 {
            return None;
        }
        count = u64at(end64 + 32)?;
        at = u64at(end64 + 48)?;
    }
    let mut at = at as usize;
    let mut files = Vec::new();
    for _ in 0..count {
        if u32at(at)? != CENTRAL || u16at(at + 10)? != 0 {
            return None;
        }
        let (crc, mut size, name_len, extra_len, mut offset) = (u32at(at + 16)?, u64::from(u32at(at + 24)?), usize::from(u16at(at + 28)?), usize::from(u16at(at + 30)?), u64::from(u32at(at + 42)?));
        let name = String::from_utf8(zip.get(at + 46..at + 46 + name_len)?.to_vec()).ok()?;
        let mut extra = at + 46 + name_len + 4;
        if size == u64::from(u32::MAX) {
            size = u64at(extra)?;
            extra += 16;
        }
        if offset == u64::from(u32::MAX) {
            offset = u64at(extra)?;
        }
        let local = offset as usize;
        if u32at(local)? != LOCAL {
            return None;
        }
        let data = local + 30 + usize::from(u16at(local + 26)?) + usize::from(u16at(local + 28)?);
        let bytes = zip.get(data..data + size as usize)?.to_vec();
        if crc32(&bytes) != crc {
            return None;
        }
        files.push((name, bytes));
        at += 46 + name_len + extra_len;
    }
    Some(files)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crc32_is_the_one_every_unzip_checks() {
        assert_eq!(crc32(b""), 0);
        assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
        assert_eq!(crc32(b"The quick brown fox jumps over the lazy dog"), 0x414F_A339);
    }

    #[test]
    fn what_is_written_reads_back_file_for_file() {
        // 2026-11-05 14:07:30 UTC.
        let mut zip = ZipWriter::new(20_762 * crate::civil::DAY_MS + (14 * 3600 + 7 * 60 + 30) * 1000);
        zip.file("README.txt", b"read me");
        zip.file("groep-\u{e9}\u{e9}n/index.html", b"<p>hallo</p>");
        zip.file("empty", b"");
        let bytes = zip.finish();
        assert_eq!(&bytes[..4], b"PK\x03\x04");
        // The DOS stamp of the first file: time, then date.
        assert_eq!(u16::from_le_bytes([bytes[10], bytes[11]]), (14 << 11) | (7 << 5) | 15);
        assert_eq!(u16::from_le_bytes([bytes[12], bytes[13]]), (46 << 9) | (11 << 5) | 5);
        let files = read_stored(&bytes).expect("an archive");
        assert_eq!(files, vec![("README.txt".to_owned(), b"read me".to_vec()), ("groep-\u{e9}\u{e9}n/index.html".to_owned(), b"<p>hallo</p>".to_vec()), ("empty".to_owned(), Vec::new())]);
        assert_eq!(read_stored(&bytes[..bytes.len() - 1]), None);
        assert_eq!(read_stored(&ZipWriter::new(0).finish()), Some(Vec::new()), "an empty archive is one");
    }

    #[test]
    fn more_files_than_sixteen_bits_count_get_the_zip64_records() {
        let mut zip = ZipWriter::new(0);
        for i in 0..70_000u32 {
            zip.file(&format!("f/{i}"), &i.to_le_bytes());
        }
        let bytes = zip.finish();
        let files = read_stored(&bytes).expect("an archive");
        assert_eq!(files.len(), 70_000);
        assert_eq!(files[69_999], ("f/69999".to_owned(), 69_999u32.to_le_bytes().to_vec()));
    }
}
