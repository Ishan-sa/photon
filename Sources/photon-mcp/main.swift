import Foundation
import PhotonAgent
import PhotonCore

// Photon's MCP server (stdio). Add it to an agent, e.g.:
//   claude mcp add photon -- /Applications/Photon.app/Contents/MacOS/photon-mcp
LibraryFile.onKept = { file, copy in
    FileHandle.standardError.write(Data("\(file.lastPathComponent) couldn't all be read, so a copy was kept as \(copy.path).\n".utf8))
}
CloudProvider.useAppSettings()
await MCPServer.serveStdio()
