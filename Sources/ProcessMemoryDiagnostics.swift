import Foundation
import os

enum ProcessMemoryDiagnostics {
    static var availableBytes: UInt64 {
        UInt64(os_proc_available_memory())
    }

    static var availableMemoryDescription: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(availableBytes),
            countStyle: .memory
        )
    }
}
