import SwiftUI

// The standalone macOS 27 CLI SDK ships the State wrapper without the SwiftUI macro plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>
