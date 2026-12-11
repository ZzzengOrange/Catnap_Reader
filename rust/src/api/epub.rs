// epub.rs —— Flutter 阅读器的 EPUB 后端 架构（这段注释就是提纲） ================================ load_epub 打开一次文件，驱动 rc-zip 的 ArchiveFsm 解析 ZIP 中央目录 （不解压任何内容），结果存进全局 Lazy<RwLock<HashMap<String, Arc<CachedArchive>>>>。同一路径的第二次调用是瞬时的空操作（幂等）。read_epub_file 1. 持读锁期间只做 Arc::clone（< 1µs）。2. 在预建索引里 O(1) 查到条目的规范化路径。3. 打开一个全新的文件句柄（不持有任何锁），驱动 EntryFsm 从该条目的 header_offset 顺序读取。=> N 个并发的 WebView 拦截请求可以并行解压，锁竞争为零。close_epub 阅读器关闭时把缓存条目丢掉，释放内存。

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::sync::Arc;

use once_cell::sync::Lazy;
use parking_lot::RwLock;
use positioned_io::ReadAt;
use rc_zip::fsm::{ArchiveFsm, EntryFsm, FsmResult};
use rc_zip::parse::{Archive, Entry};

// 常量

/// 单个条目允许的最大原始（解压后）大小 —— zip-bomb 防护。
const MAX_UNCOMPRESSED_BYTES: u64 = 50 * 1024 * 1024; // 50 MiB

// 全局缓存

/// 服务一本 EPUB 的全部读取所需要的东西（不用重新解析）。
struct CachedArchive {
    /// 解析好的 ZIP 元信息（只有中央目录，没有文件内容）。
    archive: Archive,
    /// 规范化后的条目名 → `archive.entries()` 里的下标。
    index: HashMap<String, usize>,
}

/// 全局书库：路径 -> 已解析的中央目录索引。
static EPUB_CACHE: Lazy<RwLock<HashMap<String, Arc<CachedArchive>>>> =
    Lazy::new(|| RwLock::new(HashMap::new()));

// 路径规范化

/// 把条目路径规范化，方便查表：- 反斜杠 → 正斜杠（有些 EPUB 是用 Windows 工具打包的） - 去掉所有开头的 `/` 和 `./`
fn normalize_path(name: &str) -> String {
    let s = name.replace('\\', "/");
    let mut s: &str = s.as_str();
    // 循环剥离：".//foo" 这种要剥两次
    loop {
        let stripped = s.trim_start_matches('/').trim_start_matches("./");
        if stripped.len() == s.len() {
            break; // 长度没变 = 没剥掉任何东西 = 结束
        }
        s = stripped;
    }
    s.to_owned() // 借用 → 拥有（≈ 复制成 String 还给调用方）
}

/// 判断路径是不是媒体文件。
fn is_media_file(path: &str) -> bool {
    // rsplit('.').next() 取"最后一个点之后"的部分（扩展名）；
    let ext = path.rsplit('.').next().unwrap_or("").to_lowercase();
    matches!(
        ext.as_str(),
        "mp4" | "mp3" | "ogg" | "webm" | "wav" | "m4a" | "avi" | "mov"
    )
}

// 用 ArchiveFsm + 定位读取，一次性解析 ZIP 中央目录

/// 只解析传入文件句柄所对应 ZIP/EPUB 的中央目录。
fn parse_central_directory(file: &File, file_size: u64) -> Result<Archive, String> {
    let mut fsm = ArchiveFsm::new(file_size);
    loop {
        // FSM 说"我还需要数据，请在 offset 处给我"
        if let Some(offset) = fsm.wants_read() {
            let space = fsm.space(); // FSM 内部缓冲区的空位
            let n = file
                .read_at(offset, space) // 定位读取：不影响文件位置
                .map_err(|e| format!("read_at {offset}: {e}"))?;
            if n == 0 {
                return Err("unexpected EOF while reading ZIP central directory".to_string());
            }
            fsm.fill(n); // 告诉 FSM 我填了 n 个字节
        }
        // 推进一步状态机
        match fsm
            .process()
            .map_err(|e| format!("invalid ZIP/EPUB structure: {e}"))?
        {
            FsmResult::Continue(next) => fsm = next, // 需要更多数据
            FsmResult::Done(archive) => return Ok(archive), // 中央目录解析完毕
        }
    }
}

// 公开 API（由 Dart 通过 flutter_rust_bridge 调用）

/// 解析 `epub_path` 对应 EPUB 的 ZIP 中央目录并缓存结果。
pub fn load_epub(epub_path: String) -> Result<(), String> {
    // 快路径：已经缓存了。
    {
        let guard = EPUB_CACHE.read();
        if guard.contains_key(&epub_path) {
            return Ok(());
        }
    } // ← 读锁在这里释放（别把它带到下面的耗时操作里）

    // 打开文件（只用于解析，作用域结束就关闭）。
    let file =
        File::open(&epub_path).map_err(|e| format!("load_epub: cannot open '{epub_path}': {e}"))?;
    let file_size = file
        .metadata()
        .map_err(|e| format!("load_epub: cannot stat '{epub_path}': {e}"))?
        .len(); // 中央目录在文件末尾，必须知道文件多长才能定位

    // 一次性解析中央目录 —— 不解压任何文件内容。
    let archive =
        parse_central_directory(&file, file_size).map_err(|e| format!("load_epub: '{epub_path}': {e}"))?;

    // 建立「规范化名 → 条目下标」的查找表。
    let entry_count = archive.entries().count();
    let mut index: HashMap<String, usize> = HashMap::with_capacity(entry_count);
    for (i, entry) in archive.entries().enumerate() {
        index.insert(normalize_path(&entry.name), i);
    }

    let cached = Arc::new(CachedArchive { archive, index });

    let mut guard = EPUB_CACHE.write();
    // 解析期间可能有别的线程已经插入了；
    guard.entry(epub_path).or_insert(cached);

    Ok(())
}

/// 读取并解压 EPUB 里的单个文件。
pub fn read_epub_file(epub_path: String, file_path: String) -> Result<Option<Vec<u8>>, String> {
    let normalised = normalize_path(&file_path);

    if is_media_file(&normalised) {
        // 媒体文件直接忽略，省内存。
        return Ok(Some(vec![]));
    }

    // 1. 从缓存克隆 Arc —— 读锁只覆盖"一次查表 + 一次克隆"。
    let cached: Arc<CachedArchive> = {
        let guard = EPUB_CACHE.read();
        guard
            .get(&epub_path)
            .ok_or_else(|| "read_epub_file: EPUB not loaded; call load_epub first".to_string())?
            .clone()
    };
    // 读锁在这里释放 从这里开始的每一行，都不持有任何全局锁。

    // 2. 通过预建的规范化名字表解析条目下标。
    let entry_index = match cached.index.get(&normalised) {
        Some(&i) => i,
        None => return Ok(None), // 这个 EPUB 里没有这个条目
    };

    // 取出并克隆条目元信息（很便宜：栈上的结构体 + 几个小 String）。
    let entry: Entry = cached
        .archive
        .entries()
        .nth(entry_index)
        .expect("entry index is always valid because it was built from the same archive")
        .clone();

    // 3. zip-bomb 防护：拒绝原始大小超过上限的条目。
    if entry.uncompressed_size > MAX_UNCOMPRESSED_BYTES {
        return Err(format!(
            "read_epub_file: entry '{normalised}' uncompressed size {} \
             exceeds the 50 MiB safety limit",
            entry.uncompressed_size
        ));
    }

    // 4. 为这次解压开一个全新的、私有的文件句柄。
    let mut file = File::open(&epub_path)
        .map_err(|e| format!("read_epub_file: cannot open '{epub_path}': {e}"))?;

    // seek 到这个条目的本地文件头，让 EntryFsm 能按顺序读到 [本地头][压缩数据][可选数据描述符]。
    file.seek(SeekFrom::Start(entry.header_offset))
        .map_err(|e| format!("read_epub_file: seek to local header: {e}"))?;

    // 5. 驱动 EntryFsm 解压这个条目。
    let capacity = entry.uncompressed_size as usize;
    let mut out = vec![0u8; capacity];
    let mut out_pos: usize = 0;
    let mut fsm = EntryFsm::new(Some(entry), None);

    loop {
        // 状态机需要输入时，喂压缩数据给它。
        if fsm.wants_read() {
            let space = fsm.space();
            let n = file
                .read(space)
                .map_err(|e| format!("read_epub_file: read error: {e}"))?;
            fsm.fill(n);
        }

        // 把剩余的输出切片交给状态机；
        let slice_start = out_pos.min(out.len());
        let out_slice = &mut out[slice_start..];
        match fsm
            .process(out_slice)
            .map_err(|e| format!("read_epub_file: decompression error: {e}"))?
        {
            FsmResult::Continue((next_fsm, outcome)) => {
                out_pos += outcome.bytes_written;
                fsm = next_fsm;
            }
            FsmResult::Done(_) => break,
        }
    }

    // 万一 uncompressed_size 被补过零，截到真实长度。
    out.truncate(out_pos);
    Ok(Some(out))
}

/// 移除 `epub_path` 的缓存元信息。
pub fn close_epub(epub_path: String) {
    let mut guard = EPUB_CACHE.write();
    guard.remove(&epub_path);
}

// 测试

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_strips_prefixes() {
        assert_eq!(normalize_path("/OEBPS/a.xhtml"), "OEBPS/a.xhtml");
        assert_eq!(normalize_path("./OEBPS/a.xhtml"), "OEBPS/a.xhtml");
        assert_eq!(normalize_path(".//OEBPS\\a.xhtml"), "OEBPS/a.xhtml");
        assert_eq!(normalize_path("OEBPS/a.xhtml"), "OEBPS/a.xhtml");
    }

    #[test]
    fn media_is_short_circuited() {
        assert!(is_media_file("a/b/c.MP4"));
        assert!(!is_media_file("a/b/c.xhtml"));
        assert!(!is_media_file("noextension"));
    }

    #[test]
    fn media_check_is_case_insensitive() {
        assert!(is_media_file("x.Mp3"));
        assert!(is_media_file("x.WEBM"));
    }

    /// 未 load 就读取，应当给出明确的错误而不是 panic。
    #[test]
    fn read_without_load_reports_error() {
        let err = read_epub_file("/no/such/book.epub".to_string(), "a.xhtml".to_string())
            .unwrap_err();
        assert!(err.contains("call load_epub first"), "实际错误：{err}");
    }

    #[test]
    #[ignore = "需要 CATNAP_PROBE 指向一本真实 EPUB"]
    fn real_epub_roundtrip() {
        let p = std::env::var("CATNAP_PROBE")
            .expect("请设置 CATNAP_PROBE=<某本真实 EPUB 的绝对路径>");

        load_epub(p.clone()).unwrap();

        // 1) deflate 压缩的正文
        let bytes = read_epub_file(p.clone(), "OEBPS/Text/ch1.xhtml".to_string())
            .unwrap()
            .expect("deflate 条目应该找到");
        let text = String::from_utf8(bytes).unwrap();
        assert!(!text.is_empty(), "正文解压出来是空的");

        // 2) stored（未压缩）的图片：长度必须和原文件一致
        let img = read_epub_file(p.clone(), "OEBPS/Images/pic.jpg".to_string())
            .unwrap()
            .expect("stored 条目应该找到");
        assert_eq!(img.len(), 1024, "图片字节数不对，CRC/长度处理有问题");

        // 3) 前导 ./ 的路径要能规范化后命中
        let ok = read_epub_file(p.clone(), "./OEBPS/Text/ch1.xhtml".to_string()).unwrap();
        assert!(ok.is_some(), "前导 ./ 的路径没有被规范化");

        // 4) 不存在的条目 → Ok(None)（404 是正常业务，不是 Err）
        let missing = read_epub_file(p.clone(), "OEBPS/nope.xhtml".to_string()).unwrap();
        assert!(missing.is_none(), "不存在的条目应该返回 Ok(None)");

        // 5) 媒体文件短路成空数组（存在但故意不给内容）
        let media = read_epub_file(p.clone(), "OEBPS/song.mp3".to_string()).unwrap();
        assert_eq!(media.map(|v| v.len()), Some(0), "媒体文件应该短路成空数组");

        // 6) load_epub 幂等；
        load_epub(p.clone()).unwrap();
        let again = p.clone();
        close_epub(p);
        let gone = read_epub_file(again, "OEBPS/Text/ch1.xhtml".to_string()).unwrap_err();
        assert!(gone.contains("call load_epub first"), "关书后应报未加载");
    }
}
