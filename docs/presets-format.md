# Preset files (`.photonpresets`)

Edit ▸ Presets ▸ **Export/Import Presets…** and the Preset Manager's **Save Set…** write, and **Import** and
**Load…** read, Photon's own preset file. It holds any of Compose's libraries, with nothing rounded.
`photon-cli compose-presets export <file>` / `import <file>` use the same files. Brushes, gradients and
swatches can also go in Photoshop's `.abr`, `.grd`, `.ase` and `.aco`, one kind to a file.

A `.photonpresets` file is UTF-8 JSON, one object:

```json
{
  "format": "photon-presets",
  "version": 1,
  "swatches": { "groups": [ … ], "loose": [ … ] },
  "patterns": [ { "id": "…", "name": "Weave", "files": { "png": "iVBOR…" } } ]
}
```

| Key | Meaning |
| --- | --- |
| `format` | Always `photon-presets`. Anything else is refused. |
| `version` | `1`. A newer version is refused with a message that says so. |
| `brushes` | Brush presets in groups, as in `Brushes.json`. |
| `tips` | The tip pictures of the brushes and tool presets: a PNG in base64 (8 or 16 bits, dark paints) by the id they use. The id comes from the picture, so a tip that doesn't match its id is left out. |
| `swatches` | Swatches in groups, as in `Swatches.json`. |
| `gradients`, `gradientGroups` | Gradients, each with its group, and the groups in order. |
| `styles` | Layer styles. |
| `patterns` | `id`, `name` and `files`: the tile as a PNG in base64 under `png`, and any others the pattern has (its ink plates, for CMYK documents). `needed: true` marks a pattern that wasn't chosen itself but that a brush, style, tool preset or action in the file uses. |
| `shapes` | Custom shapes, as paths. |
| `crops` | Crop tool presets. |
| `toning` | HDR Toning presets. |
| `actions` | Actions with their steps. |
| `tools` | Tool presets: `tool`, its `settings` by name (`photon-cli compose-presets options --tool brush` lists them), and `foreground` and `background` when it has colours. |

Every key but the first two is optional. An entry that can't be read is left out and the import says so.

## What importing does

Importing only adds; nothing in the libraries is changed or removed.

- A preset with the same name and the same content as one that's there is skipped.
- One with the same name and other content is added beside it as “Name 2”.
- Groups go into the group of the same name, or make one.
- Photon's own presets are skipped: every Photon has them.
- When a pattern's id is taken by another picture, the pattern gets a new id, and so does everything in the file that uses it.

A folder export has a file for each kind, `.abr`, `.grd` and `.ase` where there is such a format, and doesn't
write over files that are there. A folder import reads all the preset files in it.
