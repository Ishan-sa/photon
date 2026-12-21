# Liquify mesh files (`.photonmesh`)

Filter ▸ Liquify ▸ Load Mesh Options ▸ **Save Mesh…** writes, and **Load Mesh…** / **Load Last Mesh** read,
Photon's own mesh file. Photoshop's `.msh` format is proprietary and undocumented, so Photon doesn't read or
write it. `photon-cli doc liquify <doc> <layer> save-mesh <path>` / `load-mesh <path>` use the same files.

A `.photonmesh` file is UTF-8 JSON, one object:

```json
{
  "format": "photon.liquify-mesh",
  "version": 1,
  "mesh": {
    "cols": 256,
    "rows": 171,
    "width": 6000,
    "height": 4000,
    "offsets": "eJzt…"
  }
}
```

| Key | Meaning |
| --- | --- |
| `format` | Always `photon.liquify-mesh`. Anything else is refused ("This file isn't a Liquify mesh"). |
| `version` | `1`. A newer version is refused with a message naming it. |
| `mesh.cols`, `mesh.rows` | Nodes across and down, 2…256 each. Nodes are spread evenly over the mesh area, the first and last on its edges. |
| `mesh.width`, `mesh.height` | The area the mesh spans, in px: the bounds of the layer it was saved from. |
| `mesh.offsets` | Optional (absent = no distortion). Base64 of zlib-compressed little-endian `Float32` pairs, `dx, dy` per node, rows from the top, left to right, in px with y down. The content shown at a node comes from node + offset (a backward map); between nodes offsets are interpolated bilinearly. |

What's saved is the whole distortion: brush strokes and Face-Aware Liquify sliders baked together, as
Photoshop's mesh is. The freeze mask, the detected faces and the slider values aren't saved.

Loading stretches the mesh to the layer being liquified (offsets scale with the size ratio, x and y
separately) and replaces its distortion; the layer's freeze mask and its faces stay, the face sliders
go back to 0. **Load Last Mesh** loads the mesh of the last Liquify applied with OK (kept in
`~/Library/Application Support/Photon/Liquify/Last Mesh.photonmesh` between launches).
