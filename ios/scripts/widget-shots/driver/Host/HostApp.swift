import SwiftUI

/// The app the driver is built against; widget-shots.sh never opens it.
@main
struct HostApp: App {
    var body: some Scene { WindowGroup { Text("Widget shots driver") } }
}
