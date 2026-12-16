import Foundation
import Darwin

/// Снимок объекта по пути, без перехода по конечной символической ссылке.
public struct FileIdentity: Codable, Hashable, Sendable {
    let device: Int32
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanoseconds: Int64
    let changeSeconds: Int64
    let changeNanoseconds: Int64

    init(_ info: stat) {
        device = info.st_dev
        inode = UInt64(info.st_ino)
        birthSeconds = Int64(info.st_birthtimespec.tv_sec)
        birthNanoseconds = Int64(info.st_birthtimespec.tv_nsec)
        changeSeconds = Int64(info.st_ctimespec.tv_sec)
        changeNanoseconds = Int64(info.st_ctimespec.tv_nsec)
    }

    init(device: Int32, inode: UInt64, birthSeconds: Int64, birthNanoseconds: Int64,
         changeSeconds: Int64, changeNanoseconds: Int64) {
        self.device = device
        self.inode = inode
        self.birthSeconds = birthSeconds
        self.birthNanoseconds = birthNanoseconds
        self.changeSeconds = changeSeconds
        self.changeNanoseconds = changeNanoseconds
    }

    public static func read(at path: String) -> Self? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Self(info)
    }

    func isSameObject(as other: Self) -> Bool {
        device == other.device && inode == other.inode &&
            birthSeconds == other.birthSeconds && birthNanoseconds == other.birthNanoseconds
    }
}
