import Foundation

/// A directory that a command writes its files into, and that the next run
/// of the command empties.
struct OutputDirectory {
    let url: URL
    /// The file that tells the command's directory from another.
    let marker: String
    let subdirectories: [String]
    /// The command's name for the error, such as "a crawl's".
    let owner: String

    /// Creates the directory and its subdirectories, or empties the one an
    /// earlier run wrote. Throws for a directory that holds other files.
    func prepare() throws {
        let files = FileManager.default
        // Finder adds .DS_Store to a directory someone opens to view the screenshots.
        let held =
            (files.fileExists(atPath: url.path) ? try files.contentsOfDirectory(atPath: url.path) : [])
            .filter { $0 != ".DS_Store" }
        if !held.isEmpty {
            guard held.contains(marker), Set(held).isSubset(of: Set([marker] + subdirectories)) else {
                throw MobileControlError.message(
                    "\(url.path) holds files that are not \(owner): give another --output")
            }
            for name in held { try files.removeItem(at: url.appending(path: name)) }
        }
        for directory in subdirectories {
            try files.createDirectory(at: url.appending(path: directory), withIntermediateDirectories: true)
        }
    }
}
