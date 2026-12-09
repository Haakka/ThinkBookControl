import AppKit
import Darwin

// Apply NullMoth NVMTL high-refresh optimizations before AppKit/Metal initialization.
private let nvmtlOverrides: [(String, String)] = [
    ("NVMTL_PROCESS_ENV", "1"),
    ("NVRM_610_BOOST", "apps"),
    ("NVMTL_SURFIN_UPLOAD", "cpu"),
    ("NVMTL_IMAGE_POOL", "1"),
    ("NVMTL_PRIVATE_POOL", "1"),
    ("NVMTL_NO_FPS", "1"),
    ("NVMTL_LOG_PATH", "/dev/null"),
]
for (key, value) in nvmtlOverrides {
    setenv(key, value, 1)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
