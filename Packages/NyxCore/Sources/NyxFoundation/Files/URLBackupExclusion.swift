import Foundation

extension URL {
  /// Leaves the file or folder out of device and iCloud backups.
  public func excludeFromBackup() throws {
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var url = self
    try url.setResourceValues(values)
  }
}
