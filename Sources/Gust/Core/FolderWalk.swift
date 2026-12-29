import Foundation

/// Measures one folder tree on several threads. Reads whole directories at a time with
/// getattrlistbulk, which avoids a system call per file.
final class FolderWalk: @unchecked Sendable {
    /// A file with several hard links. Deleting the tree frees it only if all of them are inside.
    private struct LinkedFile {
        let bytes: Int64
        let links: UInt32
        var seen: UInt32 = 1
    }
    private struct Tally {
        var bytes: Int64 = 0
        var newest = 0
        var linked: [UInt64: LinkedFile] = [:]
    }

    private let skip: Set<String>
    // Everything below is guarded by the condition.
    private let condition = NSCondition()
    private var pending: [String]
    private var active = 0
    private var total = Tally()

    init(_ path: String, skip: Set<String>) {
        pending = [path]
        self.skip = skip
    }

    func run() -> FolderMeasure {
        // Small trees finish here, without the cost of starting threads.
        var tally = Tally()
        var scanned = 0
        withBuffer { buffer in
            while scanned < 32, let folder = pending.popLast() {
                pending += read(folder, buffer, &tally)
                scanned += 1
            }
        }
        merge(tally)
        if !pending.isEmpty {
            DispatchQueue.concurrentPerform(iterations: min(8, ProcessInfo.processInfo.activeProcessorCount)) { _ in work() }
        }
        let bytes = total.linked.values.filter { $0.seen >= $0.links }.reduce(total.bytes) { $0 + $1.bytes }
        return FolderMeasure(bytes: bytes, newest: total.newest > 0 ? Date(timeIntervalSince1970: TimeInterval(total.newest)) : .distantPast)
    }

    private func work() {
        var tally = Tally()
        withBuffer { buffer in
            while let folder = next() {
                let found = read(folder, buffer, &tally)
                condition.lock()
                pending += found
                active -= 1
                if !found.isEmpty || active == 0 { condition.broadcast() }
                condition.unlock()
            }
        }
        condition.lock()
        merge(tally)
        condition.unlock()
    }

    /// Waits for a folder to read. Returns nil once nothing is left and no thread can add more.
    private func next() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while pending.isEmpty {
            if active == 0 { return nil }
            condition.wait()
        }
        active += 1
        return pending.removeLast()
    }

    private func merge(_ tally: Tally) {
        total.bytes += tally.bytes
        total.newest = max(total.newest, tally.newest)
        total.linked.merge(tally.linked) { LinkedFile(bytes: $0.bytes, links: $0.links, seen: $0.seen + $1.seen) }
    }

    private static let bufferSize = 128 * 1024
    private func withBuffer(_ body: (UnsafeMutableRawPointer) -> Void) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        body(buffer)
    }

    /// Adds the files of one folder to the tally and returns its subfolders.
    private func read(_ folder: String, _ buffer: UnsafeMutableRawPointer, _ tally: inout Tally) -> [String] {
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        defer { close(descriptor) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FILEID)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

        var subfolders: [String] = []
        while true {
            let count = getattrlistbulk(descriptor, &request, buffer, Self.bufferSize, 0)
            guard count > 0 else { return subfolders }
            var entry = buffer
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                if let subfolder = add(entry, &tally) { subfolders.append(folder + "/" + subfolder) }
                entry += length
            }
        }
    }

    /// Fields follow each other in the order of their attribute bits; absent ones take no space.
    private func add(_ entry: UnsafeMutableRawPointer, _ tally: inout Tally) -> String? {
        var field = entry + MemoryLayout<UInt32>.size
        func take<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { field += MemoryLayout<T>.size }
            return field.loadUnaligned(as: T.self)
        }
        let returned = take(attribute_set_t.self)
        func has(_ group: attrgroup_t, _ bit: Int32) -> Bool { group & attrgroup_t(bitPattern: bit) != 0 }

        var name = ""
        if has(returned.commonattr, ATTR_CMN_NAME) {
            let start = field
            let reference = take(attrreference_t.self)
            name = String(cString: (start + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
        }
        let type = has(returned.commonattr, ATTR_CMN_OBJTYPE) ? take(UInt32.self) : 0
        let modified = has(returned.commonattr, ATTR_CMN_MODTIME) ? take(timespec.self).tv_sec : 0
        let identifier = has(returned.commonattr, ATTR_CMN_FILEID) ? take(UInt64.self) : 0

        if type == VDIR.rawValue {
            let mounted = has(returned.dirattr, ATTR_DIR_MOUNTSTATUS) && take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
            return name.isEmpty || mounted || skip.contains(name) ? nil : name
        }
        let links = has(returned.fileattr, ATTR_FILE_LINKCOUNT) ? take(UInt32.self) : 1
        let bytes = has(returned.fileattr, ATTR_FILE_ALLOCSIZE) ? take(Int64.self) : 0
        if links > 1 {
            tally.linked[identifier, default: LinkedFile(bytes: bytes, links: links, seen: 0)].seen += 1
        } else {
            tally.bytes += bytes
        }
        if type == VREG.rawValue, name != ".DS_Store" { tally.newest = max(tally.newest, modified) }
        return nil
    }
}
