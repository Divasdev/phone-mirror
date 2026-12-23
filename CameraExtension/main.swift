import CoreMediaIO
import Foundation

// "Phone Mirror Camera", the part that macOS runs by itself while an app uses the camera. It has no windows, no
// network and no files; it only passes on the pictures that Phone Mirror hands to it.
let camera = WebcamProvider()
CMIOExtensionProvider.startService(provider: camera.provider)
CFRunLoopRun()
