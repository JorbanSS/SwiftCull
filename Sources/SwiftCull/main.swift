import Foundation
import SwiftCullKit

if SwiftCullEntry.isCommandLineInvocation() {
    exit(await SwiftCullEntry.runCLI())
}
SwiftCullEntry.runApp()
