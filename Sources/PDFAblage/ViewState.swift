import SwiftUI

// Explicitly use the established State property wrapper. The macOS 27 SDK also
// exports a same-name State macro whose plugin isn't shipped in Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>
