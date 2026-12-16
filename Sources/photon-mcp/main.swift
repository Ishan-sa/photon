import PhotonAgent
import PhotonCore

// Photon's MCP server (stdio). Add it to an agent, e.g.:
//   claude mcp add photon -- /Applications/Photon.app/Contents/MacOS/photon-mcp
CloudProvider.useAppSettings()
await MCPServer.serveStdio()
