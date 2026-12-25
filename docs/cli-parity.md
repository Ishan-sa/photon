# What the app does, and the tool that does it

Every command of the app that changes or reports on a photo, the library or a document, and the `photon-cli` / MCP tool for it. The CLI and the MCP server come from one table (`Tools.all`), so a tool here is in both.

`CommandParityTests` reads this file. It collects the titles of the buttons and menu items in the app's code, the ids of Compose's shortcut and canvas-menu commands, the menu commands in `PSCommandTable`, and its tools, and fails when one isn't in the first column below, when a tool named in the second column doesn't exist, or when a row without a tool gives no reason. So a new command needs a tool, or a row under *Left out* saying why not. Names are separated by ` · `; `%` stands for a part that varies; ids (`edit.copy`) and tools (`tool:patch`) are written as in the code. A row covers every command of that name in its mode.

What the check can't see: sliders and pickers (Develop's are all keys of `set_settings`, adjustments' are `params` in `list_layer_kinds`), a command whose title is made at run time, and whether a tool does all its command does.

## Compose

### File

| App | Tool | Notes |
| --- | --- | --- |
| `file.new` | `photon_doc_new` | Presets, artboards, Color Mode, profile and bit depth too |
| `file.saveAs` · Save As… | `photon_doc_save_as` | |
| `file.saveCopyPSD` | `photon_doc_export_psd` | `photon_doc_import_psd` opens one |
| `file.exportAs` · `layer.exportAs` · `layer.quickExport` · Export As… · Quick Export as PNG | `photon_doc_export` | Size, quality, file size limit, sRGB or Display P3; `layers`: each as its own file |
| `file.saveForWeb` · Save… | `photon_doc_save_for_web` | `dry_run` gives the sizes the dialog shows |
| Artboards to Files… · Run · Artboards to PDF… | `photon_doc_artboard` | `export`; `format` `pdf` for the PDF |
| Layers to Files… · Paths to Illustrator… · Color Lookup Tables… · Zoomify… · Image Assets · Package… · Done | `photon_doc_export_files` | A mode for each: `layers`, `paths`, `lookup`, `zoomify`, `assets`, `package`. `assets` with `on` turns Image Assets on in the document |
| Video Frames to Layers… | `photon_doc_video_frames` | Every setting of the dialog |
| Place Embedded… | `photon_doc_add_layer` | `image` |
| Open as Smart Object… | `photon_doc_new` | `from` + `smart_object` |
| `file.info` | `photon_doc_file_info` | |
| Place Linked… | `photon_doc_place_linked` | |
| Layer Comps to Files… · Layer Comps to PDF… · Apply Layer Comp · Update Layer Comp · Duplicate Layer Comp · Delete Layer Comp · Layer Comp Options… | `photon_doc_layer_comp` | `export` with a format, or `pdf` for one PDF; Last Document State is `restore` |
| Define… · Data Sets… · Apply Data Set… · Variable Data Sets… · Data Sets as Files… · Import… · Select File… · Do Not Replace · Previous · Next | `photon_doc_variables` | `define`; `add`, `set` and `delete`; `apply`; `import`; `export`. An empty value is Do Not Replace |
| Create Frame Animation · New Frame · Delete Frame · Delete Animation · Copy Frame · Copy Frames · Paste Frame… · Paste Frames… · Tween… · Reverse Frames · Optimize Animation… · Make Frames From Layers · Flatten Frames Into Layers · Match Layer Across Frames… · No delay · Once · 3 times · Forever · Other… · First Frame · Last Frame · Next Frame · Previous Frame | `photon_doc_timeline` | A frame is shown with `select` (its number); copying and pasting is `copy`; delays with `set`, looping and Optimize Animation with `options`; `export` writes a GIF, an animated PNG or HEICS |
| Create Video Timeline · Delete Timeline · Convert to Frame Animation · Convert to Video Timeline · Split at Playhead · Trim Start at Playhead · Trim End at Playhead · Move Layer In Point to Playhead · Move Layer End Point to Playhead · Fade… · Audio… · Add Media… · Add Audio… · Delete Audio Clip · Delete Keyframe · Set Start of Work Area · Set End of Work Area · Whole Timeline · Set Timeline Frame Rate… · New Video Layer from File… · Render Video… · Render… | `photon_doc_video_timeline` | the panel's moves and trims at the playhead are `set` with the times; Loop Playback and muting the playback are the app's alone |
| Crop and Straighten Photos | `photon_doc_crop_straighten` | Also straight from a scan's photo file |
| Image Processor… | `photon_doc_image_processor` | Every setting of the dialog; photos, folders or saved documents |
| Statistics… | `photon_doc_statistics` | |
| Delete All Empty Layers · Flatten All Layer Effects · Flatten All Masks | `photon_doc_script` | `delete-empty-layers`, `flatten-effects`, `flatten-masks` |
| PDF Presentation… | `photon_doc_pdf_presentation` | Multi-Page Document, or Presentation with `--presentation` |
| Conditional Mode Change… | `photon_doc_conditional_mode` | |
| Fit Image… | `photon_doc_fit_image` | |
| Lens Correction… | `photon_doc_lens_correction` | File ▸ Automate's, on files; the filter of that name is `photon_doc_filter` |
| Contact Sheet II… | `photon_doc_contact_sheet` | Every setting of the dialog; photos, folders or saved documents |
| Merge to HDR Pro… | `photon_doc_merge_hdr` | Every setting of the dialog |
| Photomerge… | `photon_doc_photomerge` | |
| Load Files into Stack… | `photon_doc_load_stack` | `align` and `smart_object` are the dialog's two boxes |
| Batch… · Create Droplet… · Play · Play From Here · Play This Step · Start Recording | `photon_doc_action` | `run`, on files or folders; `droplet` makes one, and `run` takes one too; `save` writes the steps instead of recording them |
| Insert Stop… · Delete Action · Delete Step · Duplicate · Rename… · Move Up · Move Down · Reset Actions | `photon_doc_action` | `show`, then `save` the changed steps, or `delete` |

### Edit

| App | Tool | Notes |
| --- | --- | --- |
| `edit.copy` · `edit.copyMerged` · `edit.paste` · `edit.pasteInPlace` · `edit.pasteInto` · Paste Outside | `photon_doc_copy` | `outside` with `into` is Paste Outside. One step, between documents or in one; the clipboard isn't touched |
| `edit.cut` | `photon_doc_copy` `photon_doc_area` | Copy, then `clear` (on the Background `--color` is the background colour) |
| Clear | `photon_doc_area` | `clear` |
| Paste without Formatting · Paste Lorem Ipsum | — | For type being edited in the open window; `photon_doc_set` `text=` sets a layer's words |
| Find and Replace Text… | `photon_doc_text` | `find`, `replace` |
| Check Spelling… | `photon_doc_text` | `spelling` lists the words with suggestions, `replace` changes one. Add (to this Mac's dictionary) is the person's own |
| `edit.search` | — | `photon-cli help` lists the commands |
| Clipboard · Histories · All | — | Edit ▸ Purge: the open window's memory |
| `edit.fill` · `edit.fillKey` · `edit.fillForeground` · `edit.fillBackground` · `edit.fillForegroundPreserve` · `edit.fillBackgroundPreserve` | `photon_doc_area` | `fill`, `preserve_transparency`, `mode`; `photon_doc_paint` `fill` on a pixel layer. Contents ▸ History needs the app's History, which a command has none of |
| Stroke… · `selection.stroke` | `photon_doc_area` | `stroke` |
| `edit.fade` | `photon_doc_fade` | |
| Content-Aware Fill… · `selection.contentAwareFill` | `photon_doc_content_aware_fill` | |
| Generative Fill… | `photon_doc_generative_fill` | A cloud engine only when `engine` names it. Generative Expand is `photon_doc_crop` with `fill` `generative-expand` |
| Generate Image… | `photon_doc_generate_image` | |
| Generate · Generate Similar | `photon_doc_variations` | A Generative Layer's Properties: `list`, `select`, `delete`, `generate`, `similar`. In the dialogs, Generate is `photon_doc_generative_fill`, `photon_doc_generate_image` or `photon_doc_crop` |
| `edit.contentAwareScale` | `photon_doc_content_aware_scale` | |
| Puppet Warp · `edit.puppetWarp` | `photon_doc_puppet_warp` | |
| Perspective Warp · `edit.perspectiveWarp` | `photon_doc_perspective_warp` | `planes` (Layout), `pins`, `straighten`, `auto`, `remove_warp` (Warp) |
| Auto-Align Layers… | `photon_doc_auto_align` | `reference` names the layer that stays, without locking it |
| Auto-Blend Layers… | `photon_doc_auto_blend` | |
| Define Pattern… | `photon_doc_patterns` | `define` |
| Define Custom Shape… | `photon_doc_define_shape` | |
| `edit.freeTransform` · `transform.free` · `transform.scale` · `transform.rotate` · Scale · Rotate | `photon_doc_set` | `transform.x`, `.scaleX`, `.rotation`…; an alpha channel: `photon_doc_channels` `transform` |
| `transform.skew` · `transform.distort` · `transform.perspective` · Skew · Distort · Perspective · Rotate 180° · Rotate 90° Clockwise · Rotate 90° Counter Clockwise · Flip Horizontal · Flip Vertical · `transform.rotate180` · `transform.rotateCW` · `transform.rotateCCW` · `transform.flipH` · `transform.flipV` | `photon_doc_transform` | |
| Warp · `transform.warp` · `transform.splitHorizontal` · `transform.splitVertical` · `transform.splitCrosswise` · `transform.removeWarpSplit` · Default · 3 x 3 · 4 x 4 · 5 x 5 · Custom… · Warp Text… · `type.warp` | `photon_doc_warp` | |
| `edit.colorSettings` | `photon_doc_color_settings` | |
| Assign Profile… | `photon_doc_assign_profile` | |
| Convert to Profile… | `photon_doc_convert_profile` | |
| `edit.keyboardShortcuts` · Summarize… | `photon_shortcuts` | The dialog's buttons are its actions: `set` (Accept with `replace`), `add`, `remove`, `default`, `save`, `delete`, `summarize` |
| `edit.presetManager` · `edit.exchangePresets` · Preset Manager… · Export/Import Presets… · Rename · Import · Export to File… · Export to Folder… | `photon_compose_presets` | `import` is the Preset Manager's Load… too, `export` its Save Set…; `rename`, `delete` and `move` (Move Up, Move Down) |
| New Tool Preset… · Rename Tool Preset… · Delete Tool Preset | `photon_compose_presets` | `add` with `tool` and `set` (`options` lists what a tool has), `rename` and `delete` with `kind: tools` |
| `edit.menus` | `photon_menus` | `hide`, `show`, `color` and the sets |
| Show All Menu Items | — | One look at the menus as they'd be with nothing hidden |
| `edit.toolbar` · Toolbar… | `photon_toolbar` | The dialog's buttons are its actions: `extras`, `toolbar`, `group` (Group Selected), `clear`, `reset` (Restore Defaults), `export` and `load` (Save and Load Preset…), `widgets`, `shortcuts` |
| Sky Replacement… | `photon_doc_sky_replace` | `brush`, `move` and `mask_out` are the dialog's tools and its mask |
| Import Folder… · Import Images… · Remove Selected Sky | `photon_skies` | `import`, `remove` |

### Image

| App | Tool | Notes |
| --- | --- | --- |
| Brightness/Contrast… · Exposure… · Vibrance… · Photo Filter… · Channel Mixer… · Posterize… · Threshold… · Gradient Map… · Selective Color… · `image.levels` · `image.curves` · `image.hueSaturation` · `image.colorBalance` · `image.blackWhite` · `image.invert` · `image.desaturate` | `photon_doc_add_layer` | `adjustment` with `above` and `clipped` (Desaturate: hueSaturation, saturation −100); Hue/Saturation's eyedroppers: `photon_doc_hue_range` |
| Color Lookup… · Load 3D LUT… | `photon_doc_color_lookup` | |
| Shadows/Highlights… | `photon_doc_shadows_highlights` | `photon_doc_filter` changes it later |
| Replace Color… | `photon_doc_replace_color` | |
| Match Color… · Load Statistics… · Save Statistics… | `photon_doc_match_color` | `load_statistics`, `save_statistics` |
| Equalize | `photon_doc_equalize` | |
| HDR Toning… | `photon_doc_hdr_toning` | With `bits`, also the dialog 32 → 8 or 16 Bits/Channel opens |
| Save Preset… · Delete Current Preset | `photon_doc_hdr_presets` | HDR Toning's and Merge to HDR Pro's presets |
| 32-bit Preview Options… | `photon_doc_float_preview` | The status bar's 32-bit Exposure is the window's own and isn't kept |
| Apply Image… | `photon_doc_apply_image` | `target` mask when the layer's mask is what's targeted |
| New Channel… · New Spot Channel… · Merge Spot Channel · Duplicate Channel… · Delete Channel · Channel Options… · Split Channels · Merge Channels… · `channel.load` · Load Channel as Selection | `photon_doc_channels` | The Channels panel's list; `split` and `merge` leave the documents they read as they are. Loading one is `channel:<name>` or `mask:<layer>` in any `selection`. Painting, filling and filtering one is `channel:<name>` or `mask:<layer>` as the layer of `photon_doc_paint`, `photon_doc_area` and `photon_doc_filter`, which also take `channels` for some of a layer's colour channels |
| Calculations… | `photon_doc_calculations` | A new channel, or `out` for New Document. Result ▸ Selection is the app's own: a saved selection does that job here |
| `image.autoTone` · `image.autoContrast` · `image.autoColor` | `photon_doc_auto` | |
| `image.imageSize` · `image.canvasSize` · 180° · 90° Clockwise · 90° Counter Clockwise · Arbitrary… · Flip Canvas Horizontal · Flip Canvas Vertical | `photon_doc_canvas` | Arbitrary: `direction` in degrees |
| Bitmap… · Grayscale · Duotone… · Indexed Color… · RGB Color · CMYK Color · Lab Color · Multichannel · 8 Bits/Channel · 16 Bits/Channel · 32 Bits/Channel | `photon_doc_mode` | `mode`, `bits`; `flatten` answers the question about adjustment layers, and the colour goes without asking. Bitmap, Indexed Color and Multichannel flatten without asking; their dialogs' settings are arguments |
| Color Table… | `photon_doc_color_table` | `set`, `preset`, `load`, `save` |
| Duplicate… | `photon_doc_save_as` | `merged` = Duplicate Merged Layers Only |
| Trap… | `photon_doc_trap` | |
| `image.recordMeasurements` · Default · Custom… · Place Scale Marker… · Record Measurements · Select All · Export Selected… · Check All · Delete Preset | `photon_doc_measurement` | `record`; `scale` and `presets`, `data-points`; `marker`; `log`, `delete` and `export` with `rows` |
| Ruler Tool · Count Tool | `photon_doc_measure` · `photon_doc_count` | |
| Crop · Trim… · Reveal All | `photon_doc_crop` | Trim Away is `trim_sides`. Reveal All of a layer mask is `photon_doc_mask` `reveal` |
| `tool:crop` | `photon_doc_crop` | The options bar: `ratio`, `size`, `resolution`, `preset`, `swap`, `angle`, `straighten`, `delete_pixels`, `fill` |
| `tool:perspectiveCrop` | `photon_doc_crop` | `corners` (four points, any order) with `size`, `resolution` or a size `preset` |
| New Crop Preset… · Delete Crop Preset… | `photon_doc_crop` | `save_preset` / `delete_preset`; `presets` lists them |

### Layer

| App | Tool | Notes |
| --- | --- | --- |
| `layer.new` · `layer.newDialog` · Solid Color… · Gradient… · Pattern… · Pattern Fill… | `photon_doc_add_layer` | |
| `layer.viaCopy` · `layer.viaCut` | `photon_doc_area` | `copy-to-layer`, `cut-to-layer` |
| Layer from Background… · Convert to Layer | `photon_doc_set` | `isBackground=false` |
| Duplicate Layer · Duplicate Layer… · Duplicate Layers · Delete Layer · Delete Layers · Delete · Layer · Hidden Layers · Reverse · Unite Shapes · Subtract Front Shape · Unite Shapes at Overlap · Subtract Shapes at Overlap · `layer.group` · Group from Layers · Group from Layers… · `layer.ungroup` · Ungroup Layers · `layer.front` · `layer.forward` · `layer.backward` · `layer.back` | `photon_doc_arrange` | `reverse`, `delete-hidden`; Combine Shapes is `unite`, `subtract-front`, `intersect`, `exclude` |
| Copy CSS · Copy SVG | `photon_doc_code` | the code is in the answer, or goes to `--out` |
| Mask All Objects | `photon_doc_mask_objects` | |
| `layer.hide` · `layer.lock` · `layer.lockTransparency` · `layer.blendNext` · `layer.blendPrevious` · Pass Through · Reset · Use Foreground Color | `photon_doc_set` | |
| Rename Layer… · Layer Content Options… | `photon_doc_set` | `name=`, and the layer's own values |
| Color Decontaminate… · Defringe… · Remove Black Matte · Remove White Matte | `photon_doc_matting` | |
| Disable Smart Filters · Enable Smart Filters · Add Filter Mask · Delete Filter Mask · Disable Filter Mask · Enable Filter Mask · Clear Smart Filters | `photon_doc_filter` | |
| `layer.find` · Isolate Layers | `photon_doc_info` | `filter`: what the Layers panel's filter bar picks |
| `layer.clip` · Create Clipping Mask · Release Clipping Mask | `photon_doc_clip` | |
| `layer.merge` · Merge Down · `layer.mergeVisible` · Merge Visible · `layer.stampVisible` · Flatten Image | `photon_doc_merge` | |
| Link Layers · Unlink Layers · Select Linked Layers | `photon_doc_link_layers` | |
| Hide All · Reveal Selection · Hide Selection · From Transparency · Add Mask · Apply · Apply Layer Mask · Disable · Disable Layer Mask · Enable Layer Mask · Unlink · Invert · Delete Layer Mask · Subject · Sky · Background · People · Luminance Range | `photon_doc_mask` | `selection:` takes any selection, `selection:saved:<name>` too |
| Current Path · Disable Vector Mask · Enable Vector Mask · Delete Vector Mask · Make Vector Mask · `path.vectorMask` | `photon_doc_vector_mask` | |
| Rasterize · Rasterize Layer · Rasterize Layer Style · Rasterize Vector Mask · Rasterize Type Layer · `type.rasterize` | `photon_doc_rasterize` | |
| Blending Options… · Clear Layer Style · Copy Layer Style · Paste Layer Style · Create Layers · Global Light… · Hide All Effects · Reset to Default | `photon_doc_style` | Copy and Paste are `copy-to`; the eyes are `enabled` |
| New Style… · Rename Style… · Delete Style · New · New Gradient… · New Gradient Preset… · New Gradient Group… · Rename Gradient… · Delete Gradient · Import Gradients… · Export Selected Gradients… · Rename Pattern… · Delete Pattern · Delete Shape | `photon_doc_library` | Gradient groups: `group` with save, move, rename and delete |
| New Swatch… · New Swatch Preset… · New Swatch Group… · Rename Swatch… · Delete Swatch · Rename Group… · Delete Group · Append Default Swatches · Import Swatches… · Export Selected Swatches… · Export Swatches for Exchange… · Add to Swatches | `photon_swatches` | |
| New Brush Preset… · New Brush Group… · Rename Brush… · Delete Brush · Restore Default Brushes… · Import Brushes… · Replace Brushes… · Export Selected Brushes… · Export Brush… · Export Group… · Define Brush Preset… · Clear Brush Controls | `photon_brushes` | Replace Brushes… is `load`; Clear Brush Controls is `no-shape, no-scatter…` in `settings` |
| Convert to Smart Object · Convert for Smart Filters | `photon_doc_smart_object` | `doc filter` takes pixel, text and shape layers without it |
| None · Entropy · Kurtosis · Maximum · Mean · Median · Minimum · Range · Skewness · Standard Deviation · Summation · Variance | `photon_doc_stack_mode` | Layer ▸ Smart Objects ▸ Stack Mode |
| Embed Linked | `photon_doc_embed` | |
| Relink to File… | `photon_doc_relink` | |
| Convert to Linked… · Update Modified Content · Edit Contents | `photon_doc_linked` | Edit Contents: a nested document's `contents` opens with the same tools |
| Snap to Origin | `photon_doc_set` | A new `pattern=` starts at the origin |

### Type

| App | Tool | Notes |
| --- | --- | --- |
| Convert to Paragraph Text · `type.toggleParagraph` · Create Work Path · `type.workPath` · Convert to Shape · `type.convertToShape` | `photon_doc_type` | `style` sets the characters of part of a text |
| Match Font… · Update All Text Layers · Manage Missing Fonts… | `photon_doc_text` | `match-font`, `update`, `fonts` and `replace-font` |
| Standard Ligatures · Contextual Alternates · Discretionary Ligatures · Swash · Oldstyle · Stylistic Alternates · Titling Alternates · Ornaments · Ordinals · Fractions | `photon_doc_set` `photon_doc_type` | `text.swash=on`…, `text.stylisticSets=1+3`; `style` for part of a text. A variable font's sliders: `text.axis.wght=300` |
| New Paragraph Style · New Character Style · Load Paragraph Styles… · Load Character Styles… · Style Options… · Clear Override · Redefine Style · Rename Style · Duplicate Style · Load Default Type Styles · Save Default Type Styles | `photon_doc_type_styles` | `new`, `edit`, `apply`, `clear`, `redefine`, `rename`, `duplicate`, `delete`, `load`, `save-defaults`, `load-defaults` |
| `type.fauxBold` · `type.fauxItalic` · `type.horizontal` · `type.vertical` · Horizontal · Vertical | `photon_doc_set` | `text.fauxBold`, `text.orientation`, `text.antiAlias`… |

### Select

| App | Tool | Notes |
| --- | --- | --- |
| `select.all` · All · `select.inverse` · `select.feather` · Border… · Smooth… · Expand… · Contract… · Grow · Similar · `select.transformSelection` · Transform Selection · Color Range… · `selection.colorRange` · Focus Area… · Save Selection… · `selection.save` · Load Selection… · `selection.load` · Select Pixels · Add % To Selection · Subtract % From Selection · Intersect % With Selection · Make Selection · `path.makeSelection` | `photon_doc_selection` | A selection is a list of specs (shapes, `subject`, `sky`, `wand:`, `color:`, `focus`, `layer:`…) or a saved one |
| Edit in Quick Mask Mode | `photon_doc_selection` | `brush:` paints a selection |
| `select.selectAndMask` · Select and Mask… | `photon_doc_refine_mask` | Every output; the Refine Edge Brush is left out (below) |
| `selection.makeWorkPath` | `photon_doc_selection` | `work-path` |

### Filter

| App | Tool | Notes |
| --- | --- | --- |
| `filter.cameraRaw` · Edit in Camera Raw… | `photon_doc_set` | `develop.<setting>` on image layers |
| `filter.lensCorrection` · Load Profile… | `photon_doc_filter` `photon_doc_lens_profiles` | |
| Choose… | `photon_doc_filter` | Displace's map: `map=/path/to/picture` |
| Defaults | `photon_doc_filter` | Shear's straight line: `points=0:0/100:0` |
| Load… · Save… | `photon_doc_filter` | Custom's .acf files: `load=`, `save=`; its table is `matrix=` |
| Randomize | `photon_doc_filter` | Fibers: `seed=0…65535`, as for every filter that comes out another way each time; `foreground=#rrggbb background=#rrggbb` stand in for the toolbox's colours |
| Field Blur… · Iris Blur… · Tilt-Shift… · Path Blur… · Spin Blur… | `photon_doc_filter` | `add field-blur`, `iris-blur`, `tilt-shift`, `path-blur` or `spin-blur`; pins with `field=`, `iris=`, `tilt=`, `spin=`, `path=` (its last two numbers are Edit Blur Shapes) |
| `filter.vanishingPoint` · Flip · Flop | `photon_doc_vanishing_point` | Planes, stamp, brush, copy, fill, paste, measure; `flip` and `flop` turn what is copied or pasted |
| `filter.adaptiveWideAngle` | `photon_doc_filter` | `adaptive-wide-angle`; its window's constraints: `line=`, `polygon=`, `removeline=`, `removepolygon=`, `constraints=none`, `move=` |
| `filter.liquify` · Load Mesh… · Load Last Mesh · Save Mesh… · Mask All · Invert All · Reconstruct… · Restore All | `photon_doc_liquify` | |
| `filter.last` · Edit Smart Filter… · Edit Smart Filter Blending Options… · Delete Smart Filter · Disable Smart Filter · Enable Smart Filter · Disable Smart Filters · Enable Smart Filters · Clear Smart Filters · Add Filter Mask · Delete Filter Mask · Disable Filter Mask · Enable Filter Mask · Invert Filter Mask · Update | `photon_doc_filter` | Update (a filter saved by an older Photon): `exact=on` |
| Neural Filters… · Picture… · Stop | `photon_doc_neural` | The five outputs, and `update` for the double-click on its Smart Filter. `reference` or `reference_layer` is the Reference menu. A run is stopped with ⌃C |
| Plug-ins… · Install Plug-in… · Remove | `photon_plugins` | Filter ▸ a plug-in is `photon_doc_filter` `add <identifier>`. Installing leaves it off, as in the app, unless `on` is given |
| Turn On | `photon_plugins` | An Image Unit: `on <its identifier>`, which runs its program |
| Update to % | `photon_doc_filter` | A plug-in's filter made with another version: `set <n> update=on` |

### Paths, guides, artboards, slices

| App | Tool | Notes |
| --- | --- | --- |
| Save Path… · Duplicate Path · Delete Path · `path.delete` · Fill Path · `path.fill` · Stroke Path · `path.stroke` · `path.deleteAnchor` · `path.addAnchor` | `photon_doc_path` | Points are edited as path data: `list <name>`, then `add` with `replace` |
| New Guide… · Clear Guides · New Guide Layout… · New Guides From Shape | `photon_doc_guides` | `layout` and `from-shape` |
| Pattern Preview · Custom… · Working CMYK · Working Cyan Plate · Working Magenta Plate · Working Yellow Plate · Working Black Plate · Working CMY Plates · Legacy Macintosh RGB (Gamma 1.8) · Internet Standard RGB (sRGB) · Monitor RGB · Color Blindness - Protanopia-type · Color Blindness - Deuteranopia-type | `photon_doc_render` | `tile` and `proof`; `photon_doc_patterns` with `wrap` defines the seamless tile. Monitor RGB is the screen's own |
| Artboard… · Artboard from Group… · Artboard from Layers… | `photon_doc_artboard` | |
| Clear Slices · New Layer Based Slice · `slice.delete` · `slice.options` · `slice.promote` · `slice.combine` · `slice.divide` · `slice.front` · `slice.forward` · `slice.backward` · `slice.back` | `photon_doc_slice` | New Layer Based Slice is `add --layer` |

### Tools

| App | Tool | Notes |
| --- | --- | --- |
| `tool:move` | `photon_doc_set` `photon_doc_move_pixels` | A layer, or selected pixels; an alpha channel: `photon_doc_channels` `transform` |
| `tool:artboard` | `photon_doc_artboard` | |
| `tool:rectMarquee` · `tool:ellipseMarquee` · `tool:singleRowMarquee` · `tool:singleColumnMarquee` · `tool:lasso` · `tool:polygonLasso` · `tool:objectSelection` · `tool:quickSelection` · `tool:magicWand` | `photon_doc_selection` | |
| `tool:slice` · `tool:sliceSelect` | `photon_doc_slice` | |
| `tool:eyedropper` · `tool:colorSampler` · Eyedropper Color | `photon_doc_sample_color` | |
| Top Edges · Vertical Centers · Bottom Edges · Left Edges · Horizontal Centers · Right Edges · Horizontally · Vertically | `photon_doc_align` | Layer ▸ Align and Distribute; `to` is Align To |
| `tool:frame` · Frame from Layers… · Convert to Frame · Remove Frame | `photon_doc_frame` | |
| `tool:note` | `photon_doc_note` | |
| `tool:count` | `photon_doc_count` | |
| `tool:ruler` | `photon_doc_measure` | `straighten` is Straighten Layer |
| `tool:spotHealing` · `tool:healing` · `tool:remove` · `tool:cloneStamp` · `tool:redEye` | `photon_doc_retouch` | |
| `tool:patch` | `photon_doc_patch` | |
| `tool:contentAwareMove` | `photon_doc_content_aware_move` | |
| `tool:brush` · `tool:pencil` · `tool:eraser` · `tool:gradient` · `layer.blendExtra` | `photon_doc_paint` | On a mask: `photon_doc_area` `mask-reveal` / `mask-hide` with a `brush:` selection |
| `tool:backgroundEraser` | `photon_doc_background_eraser` | |
| `tool:magicEraser` | `photon_doc_magic_eraser` | |
| `tool:paintBucket` | `photon_doc_area` | `bucket` |
| `tool:blur` · `tool:sharpen` · `tool:smudge` · `tool:mixerBrush` · Clean Brush · Load Brush | `photon_doc_pixel_brush` | Blur, Sharpen and Smudge on an alpha channel: `layer` `channel:<name>` or `mask:<layer>` |
| `tool:dodge` · `tool:burn` · `tool:sponge` | `photon_doc_dodge_burn` | On an alpha channel: `layer` `channel:<name>` or `mask:<layer>`, and `range` |
| `tool:pen` · `tool:freeformPen` · `tool:addAnchor` · `tool:deleteAnchor` · `tool:convertPoint` · `tool:pathSelection` · `tool:directSelection` | `photon_doc_path` | Whole paths as SVG data |
| `tool:type` · `tool:verticalType` | `photon_doc_add_layer` `photon_doc_set` `photon_doc_type` | On a path and in a shape: `doc type on-path`, `in-shape`, `off-path` |
| `tool:typeMask` · `tool:verticalTypeMask` | `photon_doc_type` | `doc type select` |
| `tool:rectangle` · `tool:ellipse` · `tool:polygon` · `tool:line` · `tool:triangle` | `photon_doc_add_layer` | |
| `tool:customShape` | `photon_doc_custom_shape` | |

### Left out

| App | Tool | Why |
| --- | --- | --- |
| `file.open` · `file.openAs` · `file.close` · `file.closeAll` · `file.closeOthers` · Open · Close · Close Others | — | Windows and tabs: every tool names the document's file |
| `file.save` · Save | — | Every tool saves what it changes |
| Add Open Files | — | Adds the pictures of open windows: name the files instead (`photon_doc_export` makes one from a document) |
| Stop | — | Stops a contact sheet being made: end the command instead |
| `file.revert` | — | The tools save as they go, so there is no earlier saved state; History in the app, or a copy of the document |
| `file.print` · `file.printOne` | — | Needs the print dialog and a printer; export instead |
| `edit.undo` · `edit.redo` · Undo · `edit.toggleLastState` · New Snapshot · Rename Snapshot… · Delete Snapshot · New Document · Set History Brush Source · `tool:historyBrush` | — | History lives in the open window. An agent's change is one undo step there; `photon_doc_save_as` keeps a version |
| `edit.transformAgain` | — | Repeats the last transform made on screen: give the same values again |
| `select.deselect` · `select.reselect` · Clear Selection | — | There's no current selection to drop: each command names its own |
| `layer.selectAll` · Deselect Layers · `layer.selectNext` · `layer.selectPrevious` · `layer.addNext` · `layer.addPrevious` · `layer.selectTop` · `layer.selectBottom` · `mask.target` · `mask.targetComposite` · `channel.select` · `path.freeTransform` | — | What's highlighted in the panel: each command names its layer |
| `tool:magneticLasso` | — | Follows a hand-drawn line; `quick:`, `object:` and `polygon:` select the same things |
| `crop.reset` · Clear · Cycle Overlay · Cycle Orientation | — | Drops a crop box being drawn, empties its fields; the lines over the box |
| `edit.preferences` · Fit in Window · Fit Layer(s) on Screen · Fit Artboard on Screen · 200% · Print Size · Actual Size · Flip Horizontal · Layer Edges · Selection Edges · Pixel Grid · All · None · Show Extras Options… · `view.zoomIn` · `view.zoomOut` · `view.fit` · `view.actualPixels` · `view.200` · `view.rulers` · `view.extras` · `view.grid` · `view.guides` · `view.snap` · Smart Guides · Notes · Count · Guides · Grid · Layers · Document Bounds · `view.lockGuides` · Reset View Rotation · Mask Overlay · Slices · Lock Slices · Artboard Names · `tool:hand` · `tool:rotateView` · `tool:zoom` · `tool.screenMode` · Standard Screen Mode · Full Screen Mode With Menu Bar · Full Screen Mode · Zoom · Fit · Fit in View · 100% · Minimize · Hide Photon · Hide Others · Show All | — | How the window looks |
| `view.proofColors` · `view.gamutWarning` · Photo's Proof Profile | — | The proof on screen; `photon_doc_render` takes `proof`, and for a photo `render_preview` and `histogram` do |
| Tile All Vertically · Tile All Horizontally · 2-up Horizontal · 2-up Vertical · 3-up Horizontal · 3-up Vertical · 3-up Stacked · 4-up · 6-up · Tile · Consolidate All to Tabs · Cascade · Float in Window · Float All in Windows · Move to New Window · Match Zoom · Match Location · Match Rotation · Match All · New Window | — | How the document windows lie on screen |
| `panels.hideAll` · `panels.hideKeepTools` · `panels.brushSettings` · `panels.color` · `panels.layers` · `panels.info` · `panels.actions` · Histogram · Properties · Adjustments · Paths · Character · Paragraph · Swatches · Gradients · Brushes · Brush Settings · Navigator · Clone Source · Tool Presets · Reset Tool · Reset All Tools · Patterns · Styles · Layer Comps · Clear Recent Brushes · Reset All Locked Settings · Channels · Panel Options… · History · Tool Bar · Options Bar · Timeline · Select All Frames · Character Panel · Paragraph Panel · Glyphs Panel · Character Styles Panel · Paragraph Styles Panel · Character Styles · Paragraph Styles · Glyphs · `paint.previousPreset` · `paint.nextPreset` · Foreground · Repopulate Views · Preview… · Clear · Measurement Log | — | Panels, and what they remember for the next stroke |
| Copy Color as HTML · Copy Color's Hex Code | — | Puts the active colour on the clipboard; `photon_doc_sample_color` and `photon_swatches` return colours as hex |
| Show My Skies in Finder | — | `photon_skies` lists them |
| Save Defaults | — | What the Shadows/Highlights dialog opens with; a tool names its values |
| Reveal in Finder · Show in Finder | — | Tools return the path |
| Browse… · Choose… · Keep · Select None · Select Folder… · Add Open Files · Create · Open Settings… · Done · None · White · Black · OK · Cancel · Reset All · Export… | — | Buttons inside dialogs, whose commands are above |

## Photos

### Library

| App | Tool | Notes |
| --- | --- | --- |
| Open Folder… · Open Photo… · Find… · Enable Filters · ✓ Enable Filters · Clear Filter · Any Flag · Any Label · Any Rating · All Kinds · Picks Only · Picks and Unflagged · Rating % · Unrated · Unrated Only · Rejected · Flagged · Unflagged | `list_photos` | The filters are arguments |
| Import Photos… · Import… | `photon_import` | Apply During Import is `preset`, `metadata_preset` and `keywords` |
| Start Tethered Capture… · Stop Tethered Capture · New Shot… · Trigger Capture · Try Again | `photon_tether` | `capture` and `receive`; `shot` is New Shot. Only for a person at a terminal: macOS may ask for permission. What a pulled cable cut off is named under `missing` and stays on the card |
| Auto Import Settings… | `photon_watch_folder` | Enable Auto Import, for as long as `seconds` says |
| Edit Metadata Presets… · Edit Presets… · Delete Preset | `photon_metadata_presets` | `photon_texts` with `preset` puts one on photos, as the Metadata panel's Preset does |
| Sync Through a Folder… · Turn On… · Change… · Sync Now · Pause · Resume · Stop Syncing · Keep This · Put Back · Put This Mac's Edits Back · Bring Them Back · Reset Them Everywhere | `photon_folder_sync` | `on`, `now`, `pause`, `resume`, `stop`, `settle`, `restore`; `now` with `refill` or `resets` answers its two questions. While the app is open, `now` asks it to sync, since it has edits in memory |
| Import from Lightroom Catalog… · Choose Catalog… · Locate… · Import | `photon_lightroom_catalog` | `inspect` is the window's preview; `write_sidecars` its checkbox; `moved` its Locate… |
| Export… · Export Picks… · Export with Previous · Export % · × % Presets · Replace Them · Use Unique Names · Skip | `export` | Picks: `list_photos` with `flag` first. `preset` takes several; `video` and `video_quality` are the Video section; `existing` answers the question |
| Copy GPS Coordinates · Paste GPS Coordinates · Delete GPS Coordinates · Add GPS Coordinates to Selected Photos · Add Selected Photos · Add Selected Photos to Location | `photon_location` | `copy`, `remove` and `set`; `set --at` takes a saved location's name. `reset` goes back to the photo's own location, which the app does with Undo |
| Load Tracklog… · Auto-Tag Selected Photos · Set Time Zone Offset… | `photon_tag_from_track` | |
| New Saved Location Here · Delete Saved Location | `photon_saved_locations` | |
| Select Photos in Location | `photon_location` | `near` lists them |
| Export PDF Slideshow… · Export JPEG Slideshow… · Export Video Slideshow… · Export PDF… · Export Video… · New Template… · Delete Template · Fit to Music | `photon_slideshow` | Every setting of the module's panels, with `set`; Fit to Music only sets `slideLength` |
| Page Setup… · Auto Layout · Clear Layout · Add Cell · Delete Cell · Duplicate Cell · Rotate Cell · Send to Front · Send to Back · Use the Current Photo · Take Photos in Turn · Print to File… | `photon_print` | Every setting of the module's panels, with `set`; `paper` is Page Setup, `package` lays out cells, and `cells` in `set` places each one, with its own photo if you like; `offset`, or `offsets` in `set`, is the photo dragged inside its cell |
| Export Book to PDF… · Export Book to JPEG… · Export JPEG… · Create Saved Book… · Delete Book · Auto Layout · Clear Layout · Add Page · Add Blank Page · Add Blank · Remove Page · Move Page Back · Move Page Forward · Remove Photo from Page · Fill Cell · Whole Photo | `photon_book` | Every setting of the module's panels, with `set`; `auto` lays out photos, and `pages` in `set` gives each page its layout, photos, zoom and text |
| Export Gallery… · Export Web Photo Gallery… | `photon_web` | Every setting of the module's panels, with `set` |
| Add… · Rename… · Update with Current Settings · Remove · Import… · Export… | `photon_export_presets` | The Export dialog's presets; the filename template is `name_template` in `export` |
| Remove Photo… · Remove Photos… | `photon_trash_photos` | Move to Trash. Remove from View only changes the window |
| Toggle Flagged Status · Increase Flag Status · Decrease Flag Status | `photon_flag` | |
| None · Increase Rating · Decrease Rating | `photon_rate` `photon_label` | |
| Add Keywords… · Edit Keywords… · Add this Keyword to Selected Photos · Remove this Keyword from Selected Photos | `photon_keywords` | |
| Next Keyword Set · Previous Keyword Set · Edit Set… · Change · Restore Defaults · Delete Set… | `photon_keyword_sets` | `use` picks the set, `apply` puts its keyword `slot` on photos |
| Set Keyword Shortcut… · Set · Use This as Keyword Shortcut · Toggle Keyword “%” · Toggle Keyword Shortcut | `photon_keyword_shortcut` | |
| Save Metadata to File · Read Metadata from File | `save_xmp` `read_xmp` | |
| Enable Painting | `photon_keywords` `photon_label` `photon_flag` `photon_rate` `photon_texts` `rotate` `photon_quick_collection` | The Painter puts the same marks, preset or turn on each photo it crosses: give the tool those photos. A preset is `apply_preset`, a collection `collections` |
| Create Keyword Tag… · Create Keyword Tag Inside “%”… · Edit Keyword Tag… · Move to Top of List · Delete… · Show Photos with this Keyword · Purge Unused Keywords · Import Keywords… · Export Keywords… | `photon_keyword_list` | |
| Group into Stack · Unstack · Remove from Stack · Split Stack · Move to Top of Stack · Move Up in Stack · Move Down in Stack · Collapse / Expand Stack · Collapse All Stacks · Expand All Stacks | `photon_stack` | `mode`; `collection` for a collection's own stacks. `collapse` and `expand` take the photos: all of a folder's for the last two |
| Auto-Stack by Capture Time… · Stack | `photon_auto_stack` | `by`: time or bracket; `dry_run` gives the counts the dialog shows |
| Add to Quick Collection · Remove from Quick Collection | `photon_quick_collection` | |
| Save Quick Collection… · Clear Quick Collection · Show Quick Collection | `photon_quick_collection_all` | |
| Create Collection… · Create Collection Set… · New Collection… · New Collection Set… · Rename · Duplicate Collection · Delete · Add to Target Collection “ · Remove from Target Collection “ · Remove from Collection · Set Quick Collection as Target · Show Photos in Collection · Locate % Missing Photo%… · Remove Missing Photos from Collection | `photon_collection` | |
| Create Smart Collection… · New Smart Collection… · Edit Smart Collection… · Export Smart Collection Settings… · Import Smart Collection Settings… | `photon_smart_collection` | |
| Set Up Hard Drive… · Edit Settings… · Delete Publish Service… · Create Published Folder… · Create Published Smart Folder… · Create Published Folder Set… · Edit Published Smart Folder… · Rename… · Delete… · Publish Now · Publish · Publishing… · Republish All Photos · Mark as Up-To-Date · Mark to Republish · Remove from Published Folder · Locate % Missing Photo%… · Remove Missing Photos from Published Folder | `photon_publish` | `status` counts what the bar over the Grid does |
| Ascending · Descending | `photon_sort` | |
| Create Virtual Copy | `create_copy` | `list_copies`, `remove_copy` |
| HDR… · Panorama… · HDR Panorama… · Merge | `photon_photo_merge` | |
| HDR… · Merge Again | `photon_merge_stacks` | HDR with several stacks selected; `again` for stacks merged already |
| Enhance… · Enhance | `photon_enhance` | |
| Reset | `hdr` | Basic's HDR: `on`, `limit` (HDR Limit), `sdr_brightness`… (Preview for SDR Display's settings); Visualize HDR is `render_preview` with `view` hdr; HDR Output and Maximize Compatibility are `export` with `hdr_output`, `maximize_compatibility` |
| Reset | `lens_blur` | the Lens Blur panel: Apply, Blur Amount, Bokeh, Boost; `focus` (Subject Focus, Point/Area Focus), `focal_range`, `brush` (Refine), `depth_out` (Visualize Depth); `install_depth_model` installs the model |
| Capture Frame · Set Poster Frame · Reset Trim | `photon_video` | `trim` is the trim handles; its settings go through `set_settings` and the rest |
| Edit in Compose | `photon_doc_new` | `from` |
| Edit in %… · Edit in Other Application… · Edit | `photon_edit_in` | Makes the copy (or checks that the original may be edited) and returns its path; starts the program only with `open` |
| Use Compose · Save as New Preset · Delete Preset | `photon_external_editors` | Settings ▸ External Editing: the editors on ⌘E and ⌥⌘E, and the presets |

### Develop

| App | Tool | Notes |
| --- | --- | --- |
| Copy Settings · Copy Settings… · Copy · Paste Settings · Paste Settings from Previous · Sync Settings · Sync Settings… · Synchronize | `sync_settings` | One step; `groups` for some of them |
| Enable Auto Sync · Turn Off Auto Sync · Turn Off | `photon_auto_sync` | One change on several photos |
| Auto Tone · Auto Settings · Auto | `auto_tone` `photon_quick_develop` | Quick Develop's arrows, menus and Auto: several photos, each from where it is |
| Auto White Balance · White Balance Selector | `auto_white_balance` | |
| Convert to Black & White · Convert to Color | `set_settings` | `monochrome` |
| Reset · Reset All Edits · Reset All | `reset` `reset_group` | |
| Rotate Left · Rotate Right · Rotate Left (CCW) · Rotate Right (CW) | `rotate` | |
| Guided Upright | `straighten` | `photon_upright` with `guided` solves the guides as the app does |
| Update | `photon_upright` | Upright: Off, Auto, Guided, Level, Vertical, Full, Update |
| Auto Straighten | `auto_straighten` | |
| Crop Overlay | `crop_photo` | |
| Tone Curve · Hue · Saturation · Luminance · Black & White Mix | `targeted_adjust` | |
| Delete Control Point · Flatten Curve | `set_settings` | `curve` |
| Delete Swatch | `remove_color_swatch` | `add_color_swatch` |
| Remove Tool · Remove | `remove_object` | |
| Find Dust · Find Dust on % Photos · Find People · Find Again | `remove_distractions` `visualize_spots` | Distraction Removal: `dust`, `people` or `reflections`; `find_only` lists what it would take out; Visualize Spots saves the outline picture |
| Clone Stamp · Healing Brush | `retouch_photo` | |
| Undo Last Stroke · Clear | `remove_layer` | A Retouch layer's strokes go with it |
| Delete Layer · Delete… | `remove_layer` `delete_preset` `delete_snapshot` | |
| Duplicate Layer · Duplicate · Duplicate and Invert · Move Layer Up · Move Layer Down | `arrange_layer` | |
| Rename… · Hide · Show · Invert · Invert Mask · Delete Mask · Reveal All · Hide All · Brush · Linear Gradient · Radial Gradient · Range Mask · Add Luminance Range · Pick Color Range… · Select Subject · Add Subject · Subtract Subject · Select Sky · Select Background · Select People… · Select Object… · Subject · Sky · Background · People… · Object… · Create Mask · Warming (81) · Warming (85) · Cooling (80) · Cooling (82) · Sepia | `add_layer` `update_layer` | A mask's specs (`-` subtracts, `&` is Intersect Mask With, `!` inverts one); `detect_people` numbers the people |
| Copy After's Settings to Before · Copy Before's Settings to After · Swap Before and After Settings | `photon_before` | |
| Find Faces in Every Folder I Open · Only Find Faces in People View | `photon_faces` | `find`; the app's setting says when it looks by itself |
| Confirm “%” · Remove Name · Remove Face · Draw Face Region · Forget Found Faces | `photon_faces` | `name`, `confirm`, `unname`, `remove`, `draw`, `forget` |
| All People · Show Faces · Show Photos | `photon_faces` | `list` |
| New Snapshot | `create_snapshot` | `apply_snapshot` puts it back |
| Update with Current Settings | `update_snapshot` `update_preset` | |
| Apply · Apply to Selected Photos | `apply_preset` | One photo at a time, or `sync_settings` from the first |
| New Preset… · Create Preset… · Create | `save_preset` | |
| Create Group… · Delete Group… · Hide Group · Manage Presets… | `preset_group` | |
| Soft Proofing · ✓ Soft Proofing · Other… · Show Clipping · Clipping Indicators | `render_preview` `histogram` | `proof`, `gamut_warning`; clipping is in the histogram |

### Left out

| App | Tool | Why |
| --- | --- | --- |
| Undo · Redo · Clear History · Clear History Above This Step · Clear All · Copy History Step Settings to Before · Cut | — | History lives in the open window. An agent's change is one undo step there; a snapshot keeps a version |
| Show in Finder · Open… · Open in Compose · Reopen “%” | — | Opens a window or another app; tools return the path |
| Select All Photos · Select None · Previous Photo · Next Photo · Set Active Photo as Reference · Show All Photographs | — | What's highlighted in the window: each command names its photos |
| Open in Develop · Open in the Library · Open in Loupe · Library Module · Develop Module · Map Module · Slideshow Module · Print Module · Develop · Grid · Loupe · Compare · Survey · People · Reference View · Left / Right · Top / Bottom · Split Screen · Before Only · Info 1 · Info 2 · Cycle · Show Info Overlay · Hide Info Overlay · Show Info · Show Loupe Grid · Hide Loupe Grid · Lights On · Lights Dim · Lights Off · Next Light Mode · Full Screen Preview · Next Screen Mode · Show Top Panel · Hide Top Panel · Toolbar · Zoom In · Zoom Out · Toggle Zoom · Fit on Screen · Fit Screen · 100% · Reset View · Reset View Rotation · Mask Overlay · Show Mask Overlay · Overlay Colour · Masks Panel · Show Pins · Hide Pins · Photos Shortcuts | — | How the window looks |
| Hide Tethered Capture Window · Show Tethered Capture Window · Show Session Photos · Connection Help · Dismiss | — | The tether bar's own: `photon_tether` says the same things in its answer |
| Expand Stack · Collapse Stack · Show in Loupe · Face Regions · Hide Face Regions | — | How People shows: `photon_faces list` gives every face with its place |
| Next Map Style · Zoom to All Photos · Lock Markers · Show on Map · Select Photos · Previous Track · Next Track · Turn Off Tracklog · Show Location Filter · Show Map Info · Show Saved Location Overlay | — | What the Map module shows and selects: `location` names its photos |
| Play Slideshow · Preview Slideshow · Impromptu Slideshow · Preview · Play · Show Guides | — | Plays on the screen: `slideshow pdf`, `jpeg` and `video` make files of the same slides |
| Book Module · Multi-Page · Spread · Single Page · Show Guides | — | How the book shows: `book show` lists a saved one's pages |
| Web Module · Reload · Preview in Browser… | — | Shows the gallery: `web export` makes the same one, to open in any browser |
| Print · Print… · Printer… · Print One Copy | — | Sends pages to your printer: `print pdf` and `print jpeg` make files of the same pages |
| First Page · Previous Page · Next Page · Last Page · Show Rulers · Show Page Bleed · Show Margins and Gutters · Show Image Cells · Show Dimensions | — | What the Print module shows: `print` makes every page |
| Show Panels · Hide Panels · Show Everything · Hide Everything · Reset % · New Workspace… · Delete Workspace… · Dock · Float in Window · Collapse · Collapse All · Expand · Expand All · Solo Mode · Move to % Panel · Close | — | Panels and workspaces |
| Select Subject Settings… · Remove Model · Download (%) · Download (about 220 MB) · Use a Model File… | — | Settings, API keys and downloads are yours to change. `photon-cli install-lama` and `install-subject-model` install the models, `photon_install_enhance_models` Enhance's |
| Cancel · OK · Done · Save · Add · All · Replace · Change… · Browse… · Choose… · Choose Folder… · Choose Photos… · Check All · Check None · Uncheck All · Show All | — | Buttons inside dialogs, whose commands are above |
